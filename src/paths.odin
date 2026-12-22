package main

import "core:slice"
import "core:strings"

// Temporary geometry from clipping and Boolean operations has no node IDs.
path_root :: proc(parent: []int,i: int) -> int {
	k := i
	for parent[k] != k {
		parent[k] = parent[parent[k]]
		k = parent[k]
	}
	return k
}

// Compute one frame per connected object before any member moves.
Path_Frame :: struct {
	box: BBox2_f64,
	angle: f64,
	valid: bool,
}

path_frame :: proc(vs: ^Vector_Space_State,root: int) -> (frame: Path_Frame,partial: bool) {
	frame.angle = vs.curves[root].rot_deg
	for j := root; j >= 0; j = vs.contours.next_member[j]-1 {
		e := &vs.curves[j]
		if !art_selected(e) { partial = true }
		b := draw_bounds(art_to_draw(vs,e))
		bbox2_expand_point(&frame.box,b.min,&frame.valid)
		bbox2_expand_point(&frame.box,b.max,&frame.valid)
	}
	return
}

path_number :: proc(frame: Path_Frame,field: Inspector_Field) -> f64 {
	if field == .Pos_X { return frame.box.min.x }
	if field == .Pos_Y { return frame.box.min.y }
	return frame.angle
}

path_retag_tags :: proc(compound, island: ^u32, tags: ^map[u32]u32, id: u32) {
	for tag in ([2]^u32{compound, island}) {
		if tag^ == 0 { continue }
		if n, found := tags^[tag^]; found { tag^ = n }
		else { tags^[tag^], tag^ = id, id }
	}
}

path_retag_curves :: proc(curves: []Art_Curve) {
	tags := make(map[u32]u32, context.temp_allocator)
	for &c in curves {
		path_retag_tags(&c.compound, &c.island, &tags, c.id)
	}
}

path_ids :: proc(art: []Draw_Curve) -> []int {
	ids := make([]int,len(art),context.temp_allocator)
	ends := make(map[[4]i64]int,len(art),context.temp_allocator)
	compound := make(map[[2]u32]int,context.temp_allocator)
	for &c,i in art {
		ids[i] = i
		if c.compound != 0 {
			tag := [2]u32{c.group,c.compound}
			if j,ok := compound[tag]; ok { ids[i] = path_root(ids,j) }
			else { compound[tag] = i }
		}
		if c.kind == .Circle { continue }
		for pt in ([2]Vec2_f64{c.a,c.b}) {
			key := draw_end_key(c,pt)
			if first,ok := ends[key]; ok {
				x,y := path_root(ids,i),path_root(ids,first)
				ids[max(x,y)] = min(x,y)
			} else { ends[key] = i }
		}
	}
	for &id,i in ids { id = path_root(ids,i) }
	return ids
}

// A compound may contain both closed loops and open branches. Peel chains
// from their loose ends, leaving circles and paired loops intact.
path_prune_open :: proc(art: []$T, links: []int) {
	for mate,k in links {
		c := &art[k/2]
		if mate != -1 || c.layer != .Engrave || c.kind == .Circle { continue }
		for j := k; j >= 0; {
			next := links[j~1]
			links[j],links[j~1] = -2,-2
			j = next
		}
	}
}

path_select :: proc(art: []Draw_Curve,index: int,selected: bool,ids: []int) {
	for &c,i in art { if ids[i] == ids[index] { c.selected = selected } }
}

path_expand :: proc(art: []$T,ids: []int) {
	for c,i in art { if c.selected { art[ids[i]].selected = true } }
	for &c,i in art { c.selected = art[ids[i]].selected }
}

path_scale_active :: proc(app: ^App_State) -> bool {
	sel := app_selection(app)
	return len(sel.item_slots) == 0 && len(sel.curve_slots) > 0 && sel.bound_art == 0
}

path_preview :: proc(c: Draw_Curve,cmd: Cmd_Draw,invalid: ^bool = nil) -> Draw_Curve {
	if !cmd.whole { return draw_edit_curve(c,cmd,invalid) }
	if !c.selected || c.group != 0 { return c }
	r := c
	r.nodes = c.kind == .Cubic ? 15 : 3
	if c.kind == .Circle || c.kind == .Arc { r.nodes = 7 }
	r = draw_edit_curve(r,cmd,invalid)
	r.nodes = 0
	return r
}

Path_Op :: enum { Union, Intersect, Subtract, Reverse_Subtract, Exclude, Divide, Cut, Combine, Break_Apart, Join, Close, Clip }

// Split in curve parameter space so circles and cubics stay analytic.
path_splits :: proc(c: Draw_Curve,fences: []Draw_Curve,skip := -1) -> []f64 {
	ts := make([dynamic]f64,0,8,context.temp_allocator)
	raw := make([dynamic]f64,0,8,context.temp_allocator)
	append(&ts,0,1)
	for f,i in fences {
		if i == skip { continue }
		clear(&raw)
		draw_roots(c,f,0,1,&raw)
		append(&ts,..raw[:])
		if f.kind == .Line && c.kind == .Line || f.kind == .Arc && (c.kind == .Circle || c.kind == .Arc) {
			for pt in ([2]Vec2_f64{f.a,f.b}) {
				t := draw_near(c,pt)
				if draw_len(draw_eval(c,t)-pt) < 1e-7 { append(&ts,t) }
			}
		}
	}
	slice.sort(ts[:])
	n := 1
	for t in ts[1:] {
		if t-ts[n-1] < 1e-8 { continue }
		ts[n] = t
		n += 1
	}
	ts[n-1] = 1
	return ts[:n]
}

path_interval :: proc(c: Draw_Curve,a,b: f64) -> Draw_Curve {
	if a == 0 && b == 1 { return c }
	return draw_sub(c,a,b)
}

path_parity :: proc(q: ^Contour_Query,c: Draw_Curve) {
	switch c.kind {
	case .Line: _ = contour_line(q,c.a,c.b)
	case .Cubic: _ = contour_cubic(q,c.a,c.u,c.v,c.b)
	case .Circle:
		if draw_len(q.box.min-c.u) < draw_len(c.a-c.u) { q.inside = !q.inside }
	case .Arc:
		_ = contour_arc(q,c.u,c.a,c.b,draw_len(c.a-c.u),draw_angle(c.a-c.u),draw_angle(c.b-c.u),c.v.x>0)
	}
}

path_inside :: proc(curves: []Draw_Curve,p: Vec2_f64) -> bool {
	q := Contour_Query{box={p,p},point=true}
	for c in curves { path_parity(&q,c) }
	return q.inside
}

path_region :: proc(art: []Draw_Curve,ids: []int,p: Vec2_f64,op: Path_Op,parity: []bool) -> bool {
	for &v in parity { v = false }
	for c,i in art {
		q := Contour_Query{box={p,p},point=true,inside=parity[ids[i]]}
		path_parity(&q,c)
		parity[ids[i]] = q.inside
	}
	total,inside := 0,0
	for id,i in ids {
		if i != id { continue }
		total += 1
		if parity[id] { inside += 1 }
	}
	#partial switch op {
	case .Union,.Divide: return inside > 0
	case .Intersect: return inside == total
	case .Subtract: return parity[0] && inside == 1
	case .Reverse_Subtract: return !parity[0] && inside > 0
	case .Exclude: return inside%2 == 1
	}
	return false
}

path_boolean :: proc(art: []Draw_Curve,ids: []int,op: Path_Op,out: ^[dynamic]Draw_Curve,tag: u32) {
	parity := make([]bool,len(art),context.temp_allocator)
	other := make([]bool,len(art),context.temp_allocator)
	regions := make(map[string]u32,context.temp_allocator)
	for c,i in art {
		if op == .Cut && ids[i] != 0 { continue }
		ts := path_splits(c,art,i)
		for j in 1 ..< len(ts) {
			r := path_interval(c,ts[j-1],ts[j])
			if !draw_valid(r) { continue }
			r.compound,r.island = tag,tag
			if op == .Cut {
				r.compound = 0
				r.island = tag+u32(len(out^))
				append(out,r)
				continue
			}
			p := draw_eval(r,0.5)
			n := draw_normal(r,0.5)*1e-5
			l := path_region(art,ids,p+n,op,parity)
			h := path_region(art,ids,p-n,op,other)
			if op == .Divide {
				// Each distinct combination of covering operands is an independent region.
				// An internal edge bounds two regions in opposite directions.
				if string(transmute([]u8)parity) == string(transmute([]u8)other) { continue }
			} else if l == h { continue }
			for inside,side in ([2]bool{l,h}) {
				if !inside { continue }
				edge := side == 0 ? r : draw_reverse(r)
				if op == .Divide {
					key := string(transmute([]u8)(side == 0 ? parity : other))
					id,known := regions[key]
					if !known {
						id = tag+u32(len(regions))
						regions[strings.clone(key,context.temp_allocator)] = id
					}
					edge.island,edge.compound = id,id
				}
				repeat := false
				for prev in out^ {
					if prev.island != edge.island { continue }
					if draw_len(prev.a-edge.a) < 1e-6 && draw_len(prev.b-edge.b) < 1e-6 && draw_len(draw_eval(prev,0.5)-p) < 1e-6 {
						repeat = true
						break
					}
				}
				if !repeat { edge.layer = art[0].layer; append(out,edge) }
			}
		}
	}
}

path_result :: proc(src: []Draw_Curve,op: Path_Op,tag: u32) -> (result: []Draw_Curve,ok: bool) {
	if len(src) == 0 { return }
	if op == .Clip { return clipped_copy(src,tag) }
	ids := path_ids(src)
	count := 0
	for id,i in ids { if id == i { count += 1 } }
	out := make([dynamic]Draw_Curve,0,len(src),context.temp_allocator)
	links,_ := draw_links(src)
	if count < 2 { return }
	if op != .Cut {
		for c,i in src {
			if c.kind != .Circle && (links[2*i] < 0 || links[2*i+1] < 0) { return }
		}
	}
	path_boolean(src,ids,op,&out,tag)
	return out[:],true
}

path_insert :: proc(vs: ^Vector_Space_State,curves: []Draw_Curve,replace: bool) {
	if replace {
		n := 0
		for &c in vs.curves {
			if art_selected(&c) { continue }
			vs.curves[n] = c
			n += 1
		}
		resize(&vs.curves,n)
	}
	vector_space_clear_selection(vs)
	for curve in curves {
		c := curve
		c.nodes,c.selected = 0,true
		vs.next_item_id += 1
		append(&vs.curves,art_from_draw(vs,c,vs.next_item_id))
		vs.selected_item = vs.next_item_id
	}
	vector_space_recompute_ids(vs)
	contour_table_sync(vs)
}

path_combine :: proc(app: ^App_State,op: Path_Op) -> bool {
	vs := &app.vector_space
	if op == .Clip { return make_clipped_shape(app) }
	if op == .Join || op == .Close {
		app.draw.changed = art_bridge_selection(vs,op == .Close)
		if !app.draw.changed { app_set_status(app,"Select compatible open paths") }
		return app.draw.changed
	}
	if op == .Combine || op == .Break_Apart {
		tag := u32(0)
		for &e in vs.curves {
			if !art_selected(&e) { continue }
			if e.group != 0 || art_warp_output(&e) { return false }
			if tag == 0 { tag = e.id }
		}
		if tag == 0 { return false }
		for &e in vs.curves {
			if art_selected(&e) { e.compound = op == .Combine ? tag : 0 }
		}
		vs.contours.valid = false
		vs.revision += 1
		app.draw.changed = true
		return true
	}
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	for c in draw_collect(vs) {
		if !c.selected { continue }
		if c.group != 0 { app_set_status(app,"Unbind the artwork first"); return false }
		append(&src,c)
	}
	if len(src) == 0 { app_set_status(app,"Select artwork first"); return false }
	if !app.headless { return app_dispatch_async_load(app,.Artwork,"Combine paths",nil,src[:],op) }
	result,ok := path_result(src[:],op,vs.next_item_id+1)
	if !ok { app_set_status(app,"Check the selected paths for open ends or missing operands"); return false }
	path_insert(vs,result,true)
	app.draw.changed = true
	app_set_status(app,"%v  /  %d segments",op,len(result))
	return true
}

// Projections are disposable. Only source artwork is stored in undo and project records.
Path_Piece :: struct {
	curve: Draw_Curve,
	source, target, origin: int,
}

// A snap command names a specific destination node. Crossing a point
// without a snap never edits the topology.
art_snap_join :: proc(vs: ^Vector_Space_State,slots: []int,edited: []Draw_Curve,cmd: Cmd_Draw) -> (from,to: u32,ok: bool) {
	if !cmd.join_endpoint { return }
	for slot,i in slots {
		e := &vs.curves[slot]
		if e.kind == .Circle { continue }
		for node,j in e.ends {
			if e.nodes & (u8(1)<<uint(j)) == 0 { continue }
			p := j == 0 ? edited[i].a : edited[i].b
			if draw_len(p-cmd.snap_point) > 1e-6 { continue }
			near := make([dynamic]int,context.temp_allocator)
			draw_near_slots(vs,p,1e-6,&near)
			for k in near {
				other := &vs.curves[k]
				if other.kind == .Circle || other.group != e.group || other.island != e.island || art_warp_output(other) { continue }
				for dest,side in other.ends {
					if node == dest || other.nodes & (u8(1)<<uint(side)) != 0 { continue }
					if draw_len(vs.art_nodes[dest].position-p) <= 1e-6 { return node,dest,true }
				}
			}
		}
	}
	return
}

path_preview_contours :: proc(app: ^App_State,slots: []int,edited: []Draw_Curve) -> ^Contour_Table {
	vs := &app.vector_space
	from,to,ok := art_snap_join(vs,slots,edited,app.draw.preview)
	if !ok { return &vs.contours }
	source := make([]Art_Curve,len(vs.curves),context.temp_allocator)
	copy(source,vs.curves[:])
	for k in art_incident(&vs.contours,from) { source[k/2].ends[k%2] = to }
	ct := new(Contour_Table,context.temp_allocator)
	contour_table_build(ct,source,len(vs.art_nodes),context.temp_allocator)
	return ct
}

path_project :: proc(vs: ^Vector_Space_State,selection_export := false,profile: ^Profile_Sample = nil,include_originals := true,clip_fills := false) -> []Path_Piece {
	begin := timer_start()
	defer { if profile != nil { profile.projection += timer_elapsed_ms(begin) } }
	sources := artwork_sources(vs)
	out := make([dynamic]Path_Piece,context.temp_allocator)
	base := 0
	for src in sources {
		if src==nil || len(src.curves)==0 { continue }
		art := draw_collect(src)
		pieces := path_project_curves(vs,art[:],selection_export,profile,include_originals,clip_fills,&src.contours)
		if sources[1]==nil || len(sources[1].curves)==0 { return pieces }
		for &piece in pieces { piece.source+=base }
		append(&out,..pieces)
		base+=len(src.curves)
	}
	return out[:]
}

// Inverse-map the pointer through eligible linked placements. Only nearby
// candidates need exact interval endpoints for snapping and picking.
path_near :: proc(vs: ^Vector_Space_State,p: Vec2_f64,radius: f64,editing := false,include_generated := true) -> []Path_Piece {
	warp := editing && vs.warp.owner != 0
	Query :: struct { group: u32, p: Vec2_f64 }
	queries := make([dynamic]Query,context.temp_allocator)
	for &dst in vs.items {
		if warp { break }
		group := dst.part_group_id
		if group == 0 || !draw_match(&dst,group) { continue }
		box,ok := flat_item_world_bbox_mm(vs,&dst)
		if !ok || snap_line_outside(p,box.min,box.max,radius) { continue }
		local := draw_pose(vs,&dst,{a=p},true)
		append(&queries,Query{group,local.a})
		for &src in vs.items {
			if src.id == dst.id || !draw_match(&src,group) { continue }
			if src.proj_id != dst.proj_id && src.source_face_id != dst.source_face_id { continue }
			append(&queries,Query{0,draw_pose(vs,&src,local).a})
		}
	}
	indices := make([dynamic]int,context.temp_allocator)
	candidates := make([dynamic]Draw_Curve,context.temp_allocator)
	originals := make([dynamic]Path_Piece,context.temp_allocator)
	near := make([dynamic]int,context.temp_allocator)
	base := 0
	for src in artwork_sources(vs) {
		if src==nil || src!=vs && !include_generated { break }
		clear(&near)
		draw_near_slots(src,p,radius,&near)
		for q in queries { draw_near_slots(src,q.p,radius,&near) }
		for i in draw_unique_slots(near[:]) {
			ac := src.curves[i]
			if warp && (ac.parent_id == vs.warp.owner || i >= vs.warp.first && i < vs.warp.end) { continue }
			b := draw_bounds(art_to_draw(src,&ac))
			// Selected control handles can lie beyond the curve's own bounds.
			if ac.group == 0 && (editing && ac.nodes != 0 || !snap_line_outside(p,b.min,b.max,radius)) {
				append(&originals,Path_Piece{art_to_draw(src,&ac),base+i,-1,-1})
			}
			if editing && ac.nodes != 0 { continue }
			for q in queries {
				if ac.group != q.group || snap_line_outside(q.p,b.min,b.max,radius) { continue }
				append(&candidates,art_to_draw(src,&ac))
				append(&indices,base+i)
				break
			}
		}
		base+=len(src.curves)
	}
	if len(indices) == 0 { return originals[:] }
	out := make([dynamic]Path_Piece,context.temp_allocator)
	for piece in path_project_curves(vs,candidates[:],false,nil) {
		if piece.target < 0 { continue }
		hit := piece
		hit.source = indices[piece.source]
		append(&out,hit)
	}
	append(&out,..originals[:])
	return out[:]
}

path_project_curves :: proc(vs: ^Vector_Space_State,art: []Draw_Curve,selection_export: bool,profile: ^Profile_Sample,include_originals := true,clip_fills := false,ct: ^Contour_Table=nil) -> []Path_Piece {
	if len(art) == 0 { return nil }
	out := make([dynamic]Path_Piece,0,len(art),context.temp_allocator)
	bounds := make([]BBox2_f64,len(art),context.temp_allocator)
	for c, i in art {
		bounds[i] = draw_bounds(c)
	}
	// A closed engraving can cover a part even when no source edge touches it.
	filled: []bool
	if clip_fills {
		filled = make([]bool,len(art),context.temp_allocator)
		for path in ct.paths {
			order := ct.order[path.first:path.first+path.count]
			if !path.closed || art[order[0]/2].layer != .Engrave { continue }
			box := bounds[order[0]/2]
			valid,partial := true,false
			for end in order {
				if selection_export && art[end/2].selected != art[order[0]/2].selected { partial = true; break }
				b := bounds[end/2]
				bbox2_expand_point(&box,b.min,&valid)
				bbox2_expand_point(&box,b.max,&valid)
			}
			if !partial { for end in order { bounds[end/2],filled[end/2] = box,true } }
		}
	}
	// Reuse a single ordered placement list per component across all clipped spans.
	first := make(map[u32]int,context.temp_allocator)
	next := make([]int,len(vs.items),context.temp_allocator)
	for k := len(vs.items)-1; k >= 0; k -= 1 {
		item := &vs.items[k]
		group := item.part_group_id
		if group == 0 || !draw_match(item,group) { continue }
		next[k],first[group] = first[group],k+1
	}
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	// Free, explicitly selected and bound fills have different replication rules.
	fills: [3][dynamic]Draw_Curve
	sources: [3]int
	for &f in fills { f = make([dynamic]Draw_Curve,context.temp_allocator) }
	emit :: proc(vs: ^Vector_Space_State,out: ^[dynamic]Path_Piece,span: Path_Piece,art: []Draw_Curve,export_part: bool,first: int,next: []int,profile: ^Profile_Sample) {
		c := &art[span.source]
		// Selected free artwork already exports its complete original.
		if c.group != 0 || export_part && !c.selected { append(out,span) }
		if c.group != 0 || first == 0 { return }
		t: Timer
		if profile != nil { t = timer_start() }
		part := &vs.items[span.target]
		local := draw_pose(vs,part,span.curve,true)
		for link := first; link != 0; link = next[link-1] {
			m := link-1
			if span.target == m { continue }
			dst := &vs.items[m]
			if dst.proj_id != part.proj_id && dst.source_face_id != part.source_face_id { continue }
			append(out,Path_Piece{draw_pose(vs,dst,local),span.source,m,span.target})
		}
		if profile != nil { profile.replication += timer_elapsed_ms(t) }
	}
	// Query just the paths meeting this receiver. Bound paths use component
	// coordinates and are looked up by group instead of world bounds.
	tree := make([dynamic]Draw_Extent,0,len(art),context.temp_allocator)
	bound := make(map[u32][dynamic]int,context.temp_allocator)
	near := make([dynamic]int,context.temp_allocator)
	for c,i in art {
		if c.group==0 { append(&tree,Draw_Extent{box=bounds[i],slot=i}); continue }
		if c.group not_in bound { bound[c.group]=make([dynamic]int,context.temp_allocator) }
		append(&bound[c.group],i)
	}
	draw_extent_order(tree[:])
	if len(tree)>0 { draw_extent_build(tree[:]) }
	for &item,j in vs.items {
		if item.kind != .Part || item.missing { continue }
		part := item
		group := part.part_group_id
		has_copies := group != 0 && !part.detached && (first[group] != j+1 || next[j] != 0)
		export_part := selection_export && part.selected
		if !has_copies && !export_part && group not_in bound { continue }
		box,valid := flat_item_world_bbox_mm(vs,&part)
		if !valid { continue }
		clear(&near)
		if has_copies || export_part { draw_extent_query(tree[:],box,&near) }
		if group in bound && draw_match(&part,group) { append(&near,..bound[group][:]) }
		slice.sort(near[:])
		clear(&edges)
		if clip_fills { for &f in fills { clear(&f) } }
		head := has_copies ? first[group] : 0
		for i in near {
			c := art[i]
			if clip_fills && selection_export && c.group != 0 && !export_part && !c.selected { continue }
			if len(edges) == 0 {
				t := timer_start()
				draw_contours(vs,&part,&edges,true)
				if profile != nil {
					profile.contour += timer_elapsed_ms(t)
					profile.affected_parts += 1
				}
			}
			if len(edges) == 0 { continue }
			world := c.group == 0 ? c : draw_pose(vs,&part,c)
			if clip_fills && filled[i] {
				batch := c.group != 0 ? 2 : int(selection_export && c.selected)
				// Face tracing joins world-space edges to the ungrouped receiving mask.
				world.group = 0
				append(&fills[batch],world)
				sources[batch] = i
				continue
			}
			ts := path_splits(world,edges[:])
			for k in 1 ..< len(ts) {
				r := path_interval(world,ts[k-1],ts[k])
				if !draw_valid(r) { continue }
				p := draw_eval(r,0.5)
				dist := f64(1e-6)
				inside := part_contour_hit(vs,&part,{p,p},true,true,&dist)
				if !inside && dist >= 1e-6 { continue }
				r.group = 0
				emit(vs,&out,{r,i,j,-1},art,export_part,head,next,profile)
			}
		}
		if !clip_fills { continue }
		for &fill,k in fills {
			if len(fill) == 0 { continue }
			for r in svg_clip_engraving(fill[:],edges[:]) {
				emit(vs,&out,{r,sources[k],j,-1},art,export_part,head,next,profile)
			}
		}
	}
	if !include_originals { return out[:] }
	// Emit the complete editable source exactly once, above any coincident copies.
	for c,i in art {
		if c.group == 0 { append(&out,Path_Piece{c,i,-1,-1}) }
	}
	return out[:]
}

path_display :: proc(vs: ^Vector_Space_State,profile: ^Profile_Sample = nil) -> []Path_Piece {
	if vs.path_revision != vs.revision || vs.pieces == nil {
		if vs.pieces == nil { vs.pieces = make([dynamic]Path_Piece,vs.allocator) }
		clear(&vs.pieces)
		append(&vs.pieces,..path_project(vs,profile=profile))
		vs.path_revision = vs.revision
	}
	return vs.pieces[:]
}

