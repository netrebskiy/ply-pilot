package main

import "core:slice"
import "core:strings"

// Paths are connected components of the endpoint graph. The root is a
// temporary segment index, never a persisted array offset.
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

path_frames :: proc(vs: ^Vector_Space_State,origin := false) -> []Path_Frame {
	if !draw_selected(vs) { return nil }
	art := draw_collect(vs)
	if origin {
		i := 0
		for it in vs.items {
			if it.kind != .Artwork { continue }
			if it.in_transform {
				item := it
				item.pos_mm,item.rot_deg = it.sub_origin_mm,it.sub_origin_deg
				art[i] = draw_from_item(&item)
			}
			i += 1
		}
	}
	ids := path_ids(art[:])
	frames := make([]Path_Frame,len(art),context.temp_allocator)
	out := make([]Path_Frame,len(vs.items),context.temp_allocator)
	i := 0
	for it in vs.items {
		if it.kind != .Artwork { continue }
		frame := &frames[ids[i]]
		if !frame.valid { frame.angle = it.rot_deg }
		b := draw_bounds(art[i])
		bbox2_expand_point(&frame.box,b.min,&frame.valid)
		bbox2_expand_point(&frame.box,b.max,&frame.valid)
		i += 1
	}
	i = 0
	for it,j in vs.items {
		if it.kind != .Artwork { continue }
		out[j] = frames[ids[i]]
		i += 1
	}
	return out
}

path_number :: proc(frame: Path_Frame,field: Inspector_Field) -> f64 {
	if field == .Pos_X { return frame.box.min.x }
	if field == .Pos_Y { return frame.box.min.y }
	return frame.angle
}

path_retag_curve :: proc(c: ^Draw_Curve,tags: ^map[u32]u32,id: u32) {
	for tag in ([2]^u32{&c.compound,&c.island}) {
		if tag^ == 0 { continue }
		if n,found := tags^[tag^]; found { tag^ = n }
		else { tags^[tag^],tag^ = id,id }
	}
}

path_retag :: proc(items: []Flat_Item) {
	tags := make(map[u32]u32,context.temp_allocator)
	for &it in items {
		if it.kind == .Artwork { path_retag_curve(&it.curve,&tags,it.id) }
	}
}

path_ids :: proc(art: []Draw_Curve) -> []int {
	ids := make([]int,len(art),context.temp_allocator)
	ends := make(map[[4]i64]int,2*len(art),context.temp_allocator)
	compound := make(map[u32]int,context.temp_allocator)
	for c,i in art {
		ids[i] = i
		if c.compound != 0 {
			if j,ok := compound[c.compound]; ok { ids[i] = path_root(ids,j) }
			else { compound[c.compound] = i }
		}
		if c.kind == .Circle { continue }
		for pt in ([2]Vec2_f64{c.a,c.b}) {
			key := draw_end_key(c,pt)
			if j,ok := ends[key]; ok {
				x,y := path_root(ids,i),path_root(ids,j)
				ids[max(x,y)] = min(x,y)
			} else { ends[key] = i }
		}
	}
	for &id,i in ids { id = path_root(ids,i) }
	return ids
}

path_select :: proc(art: []Draw_Curve,index: int,selected: bool) {
	ids := path_ids(art)
	for &c,i in art { if ids[i] == ids[index] { c.selected = selected } }
}

path_expand :: proc(art: []Draw_Curve,selected := true) {
	ids := path_ids(art)
	for c,i in art { if c.selected == selected { art[ids[i]].selected = selected } }
	for &c,i in art { c.selected = art[ids[i]].selected }
}

path_scale_active :: proc(vs: ^Vector_Space_State) -> bool {
	found := false
	for it in vs.items {
		if !it.selected { continue }
		if it.kind != .Artwork || it.curve.group != 0 { return false }
		found = true
	}
	return found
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

Path_Op :: enum { Union, Intersect, Subtract, Reverse_Subtract, Exclude, Divide, Cut, Combine, Break_Apart, Join, Close }

// Split in curve parameter space so circles and cubics stay analytic.
path_splits :: proc(c: Draw_Curve,fences: []Draw_Curve,skip := -1,boxes: []BBox2_f64 = nil) -> []f64 {
	ts := make([dynamic]f64,0,8,context.temp_allocator)
	raw := make([dynamic]f64,0,8,context.temp_allocator)
	append(&ts,0,1)
	// Preserve coincident endpoint handling below, including its tolerance.
	b: BBox2_f64
	if len(boxes) > 0 {
		b = draw_bounds(c)
		b.min -= {1e-7,1e-7}
		b.max += {1e-7,1e-7}
	}
	for f,i in fences {
		if i == skip { continue }
		if len(boxes) > 0 && !draw_overlaps(b,boxes[i]) { continue }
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
	ids := path_ids(src)
	count := 0
	for id,i in ids { if id == i { count += 1 } }
	out := make([dynamic]Draw_Curve,0,len(src),context.temp_allocator)
	if op == .Combine || op == .Break_Apart {
		for c,i in src {
			r := c
			r.compound = op == .Combine ? tag : 0
			r.island = op == .Combine ? tag : tag+u32(i)
			append(&out,r)
		}
		return out[:],true
	}
	links,unbranched := draw_links(src)
	if op == .Join || op == .Close {
		if !unbranched { return }
		open := make([dynamic]int,context.temp_allocator)
		for mate,k in links { if mate < 0 && src[k/2].kind != .Circle { append(&open,k) } }
		append(&out,..src)
		for &c in out { c.island,c.compound = 0,0 }
		best := f64(1e30)
		bridge: Draw_Curve
		for a,i in open {
			for b in open[i+1:] {
				if (ids[a/2] == ids[b/2]) != (op == .Close) { continue }
				c := Draw_Curve{a=draw_points(src[a/2])[a%2],b=draw_points(src[b/2])[b%2],selected=true,layer=src[a/2].layer}
				if d := draw_len(c.b-c.a); d < best { best,bridge = d,c }
			}
		}
		if best == 1e30 { return }
		if draw_valid(bridge) { append(&out,bridge) }
		return out[:],true
	}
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
		for it in vs.items {
			if it.kind == .Artwork && it.selected { continue }
			vs.items[n] = it
			n += 1
		}
		resize(&vs.items,n)
	}
	vector_space_clear_selection(vs)
	for curve in curves {
		c := curve
		c.nodes,c.selected = 0,true
		vs.next_item_id += 1
		append(&vs.items,draw_item(c,vs.next_item_id))
		vs.selected_item = vs.next_item_id
	}
	vector_space_recompute_ids(vs)
}

path_combine :: proc(app: ^App_State,op: Path_Op) -> bool {
	vs := &app.vector_space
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

path_project :: proc(vs: ^Vector_Space_State,preview := Cmd_Draw{},selection_export := false,profile: ^Profile_Sample = nil,retained := false,parallel_parts := false) -> []Path_Piece {
	when ODIN_TEST { local_work.projections += 1 }
	begin := timer_start()
	defer { if profile != nil { profile.projection += timer_elapsed_ms(begin) } }
	art := draw_collect(vs)
	if preview.action == .Transform { for &c in art { c = path_preview(c,preview) } }
	if len(art) == 0 { return nil }
	out := make([dynamic]Path_Piece,0,len(art),context.temp_allocator)
	bounds := make([]BBox2_f64,len(art),context.temp_allocator)
	indices := make([]int,len(art),context.temp_allocator)
	n := 0
	parts := 0
	for it,i in vs.items {
		if it.kind == .Part && it.diff_kind != .Removed { parts += 1 }
		if it.kind != .Artwork { continue }
		indices[n],bounds[n] = i,draw_bounds(art[n])
		n += 1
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
	boxes := make([dynamic]BBox2_f64,context.temp_allocator)
	index := make([dynamic]Draw_Extent,context.temp_allocator)
	near := make([dynamic]int,context.temp_allocator)
	fences := make([dynamic]Draw_Curve,context.temp_allocator)
	lo,hi := 0,parts
	if parallel_parts { lo,hi = lane_range(parts) }
	part_idx := -1
	for &part,j in vs.items {
		if part.kind != .Part || part.diff_kind == .Removed { continue }
		part_idx += 1
		if part_idx < lo || part_idx >= hi { continue }
		group := part.part_group_id
		has_copies := group != 0 && !part.detached && (first[group] != j+1 || next[j] != 0)
		export_part := selection_export && part.selected
		box,valid := flat_item_world_bbox_mm(vs,&part)
		if !valid { continue }
		clear(&edges)
		clear(&index)
		complete := retained
		for c,i in art {
			if c.group == 0 && !has_copies && !export_part { continue }
			b := bounds[i]
			if c.group == 0 && (b.min.x > box.max.x || b.min.y > box.max.y || b.max.x < box.min.x || b.max.y < box.min.y) { continue }
			if c.group != 0 && !draw_match(&part,c.group) { continue }
			if len(edges) == 0 {
				t := timer_start()
				draw_contours(vs,&part,&edges,true,complete=&complete)
				clear(&boxes)
				if retained { for edge in edges { append(&boxes,draw_bounds(edge)) } }
				if retained && len(edges) >= 128 && len(art) >= 16 {
					resize(&index,len(edges))
					for bounds_e,k in boxes { index[k] = {box=bounds_e,slot=k} }
					draw_extent_order(index[:])
					draw_extent_build(index[:])
				}
				if profile != nil {
					profile.contour += timer_elapsed_ms(t)
					profile.affected_parts += 1
				}
			}
			if len(edges) == 0 { continue }
			world := c.group == 0 ? c : draw_pose(vs,&part,c)
			ts: []f64
			if len(index) > 0 {
				b = draw_bounds(world)
				b.min -= {1e-7,1e-7}
				b.max += {1e-7,1e-7}
				clear(&near)
				draw_extent_query(index[:],b,nil,&near)
				slice.sort(near[:])
				resize(&fences,len(near))
				for e,k in near { fences[k] = edges[e] }
				ts = path_splits(world,fences[:])
			} else { ts = path_splits(world,edges[:],boxes=boxes[:]) }
			for k in 1 ..< len(ts) {
				r := path_interval(world,ts[k-1],ts[k])
				if !draw_valid(r) { continue }
				p := draw_eval(r,0.5)
				dist := f64(1e-6)
				inside := false
				if complete {
					q := Contour_Query{box={p,p},point=true,nearest=&dist}
					count := len(edges)
					if len(index) > 0 {
						clear(&near)
						draw_extent_query(index[:],{p-{dist,dist},{max(p.x,index[len(index)/2].subtree.max.x)+dist,p.y+dist}},nil,&near)
						slice.sort(near[:])
						count = len(near)
					}
					for candidate in 0 ..< count {
						e := len(index) > 0 ? near[candidate] : candidate
						bb := boxes[e]
						if bb.max.x < p.x-dist || bb.max.y < p.y-dist || bb.min.y > p.y+dist { continue }
						edge := edges[e]
						if edge.kind == .Circle {
							radius := draw_len(edge.a-edge.u)
							_ = contour_ellipse(&q,edge.u,{radius,0},{0,radius})
						} else { path_parity(&q,edge) }
					}
					inside = q.inside
				} else {
					inside = part_contour_hit(vs,&part,{p,p},true,true,&dist)
				}
				if !inside && dist >= 1e-6 { continue }
				r.group = 0
				// A part-only export needs the material span even at the source placement.
				if c.group != 0 || (export_part && !c.selected) {
					append(&out,Path_Piece{r,indices[i],j,-1})
				}
				if c.group != 0 || !has_copies { continue }
				t: Timer
				if profile != nil { t = timer_start() }
				local := draw_pose(vs,&part,r,true)
				for link := first[part.part_group_id]; link != 0; link = next[link-1] {
					m := link-1
					if j == m { continue }
					copy_item := &vs.items[m]
					if copy_item.proj_id != part.proj_id && copy_item.source_face_id != part.source_face_id { continue }
					append(&out,Path_Piece{draw_pose(vs,copy_item,local),indices[i],m,j})
				}
				if profile != nil { profile.replication += timer_elapsed_ms(t) }
			}
		}
	}
	// Emit the complete editable source exactly once, above any coincident copies.
	if parallel_parts && lane_idx() != lane_count()-1 { return out[:] }
	for c,i in art {
		if c.group == 0 { append(&out,Path_Piece{c,indices[i],-1,-1}) }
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

