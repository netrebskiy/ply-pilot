package main

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

// Off is Normal. Nodes is the idle Edit tool between construction gestures.
Draw_Tool :: enum { Off, Prefix, Line, Rectangle, Pen, Circle, Arc, Nodes, Trim, Extend, Offset, Mirror, Contours, Text, Profile }
Auto_Select :: enum { Components, Sheets, Text, Nodes, Everything }
Draw_Action :: enum { Import, Combine, Frame_Source, Connected, Auto_Select, All, Box, Transform, Tool, Begin, Mode, Point, Select, Layer, Delete, Delete_Nodes, Copy, Bind, Unbind, Join_Style, Offset_Distance }
Draw_Join :: enum { Corner, Round, Bevel }
Draw_Kind :: enum u8 { Line, Cubic, Arc, Circle }

// Arrange coordinates are Y-down millimeters. Round curves store center in u
// and signed sweep in v.x. A group stores geometry relative to the part center.
Draw_Curve :: struct {
	a,b,u,v: Vec2_f64,
	group, compound, island: u32,
	kind: Draw_Kind,
	layer: Proj_Layer,
	selected: bool,
	nodes, targets: u8,
	warp_output: bool, // Derived from the live parent. Source and applied curves remain editable.
}

Draw_State :: struct {
	pending: bool,
	pending_point: Vec2_f64,
	pending_revision: u64,
	tool: Draw_Tool,
	parts_only: bool,
	join: Draw_Join,
	distance_mm: f64,
	mode, count: int,
	p,q,handle: Vec2_f64,
	layer: Proj_Layer,
	changed, pressed: bool,
	down,pen_node: Vec2_f64,
	preview: Cmd_Draw,
	dragging, snapped: bool,
	snap_point: Vec2_f64,
}

PACKED_OVERLAY :: u8(4)
PACKED_ART :: u8(5)

pack_workspace_item :: proc(vs: ^Vector_Space_State, i: int) -> Packed_Flat_Item {
	it := &vs.items[i]
	if it.kind != .Artwork { return pack_flat_item(it^) }
	return draw_pack_curve(draw_from_item(it),it.id,it.parent_id)
}

draw_pack_curve :: proc(c: Draw_Curve,id,parent: u32) -> Packed_Flat_Item {
	return {kind = PACKED_ART, pos_mm = c.a, size_mm = c.b, rot_deg = c.u.x, delta_w_mm = c.u.y,
	        delta_h_mm = c.v.x, text_height_mm = c.v.y, qty = u32(c.kind), part_group_id = c.group,
	        source_body_id=c.compound, source_face_id=c.island, id = id, parent_id = parent, sheet_rank = u16(c.layer), flags = u8(c.selected)}
}

draw_unpack :: proc(p: Packed_Flat_Item) -> Draw_Curve {
	return {a=p.pos_mm,b=p.size_mm,u={p.rot_deg,p.delta_w_mm},v={p.delta_h_mm,p.text_height_mm},
	        compound=p.source_body_id,island=p.source_face_id,selected=p.flags != 0,group=p.part_group_id,layer=Proj_Layer(p.sheet_rank),kind=Draw_Kind(p.qty)}
}

draw_record_valid :: proc(p: Packed_Flat_Item) -> bool {
	if p.kind == PACKED_ART { return p.qty <= 3 && p.sheet_rank <= 2 && draw_valid(draw_unpack(p), stored = true) }
	return p.kind <= PACKED_OVERLAY
}

restore_workspace_item :: proc(vs: ^Vector_Space_State, p: Packed_Flat_Item) {
	if p.kind == PACKED_OVERLAY { return }
	if p.kind == PACKED_ART {
		if draw_record_valid(p) {
			item := draw_item(draw_unpack(p),p.id)
			if p.parent_id != 0 { item.parent_id = p.parent_id }
			append(&vs.items,item)
		}
	} else { append(&vs.items,unpack_flat_item(p)) }
}

draw_len :: proc(d: Vec2_f64) -> f64 { return math.hypot(d.x,d.y) }
draw_dot :: proc(a,b: Vec2_f64) -> f64 { return a.x*b.x+a.y*b.y }
draw_cross :: proc(a,b: Vec2_f64) -> f64 { return a.x*b.y-a.y*b.x }
draw_perp :: proc(d: Vec2_f64) -> Vec2_f64 { return {-d.y,d.x} }
draw_angle :: proc(d: Vec2_f64) -> f64 { return math.atan2(d.y,d.x) }

draw_valid :: proc(c: Draw_Curve, stored := false) -> bool {
	for p in ([4]Vec2_f64{c.a,c.b,c.u,c.v}) {
		for v in p { if math.is_inf(v) || math.is_nan(v) { return false } }
	}
	if c.kind == .Circle || c.kind == .Arc {
		return draw_len(c.a-c.u) > 1e-8 && math.abs(c.v.x) > 1e-10 && math.abs(c.v.x) <= 2*math.PI+1e-8
	}
	// Saved cubics can be smaller than the construction tolerance.
	if stored && c.kind == .Cubic { return c.a != c.b || c.a != c.u || c.a != c.v }
	return draw_len(c.a-c.b) > 1e-8 || (c.kind == .Cubic && draw_len(c.u-c.v) > 1e-8)
}

@(test)
test_tiny_saved_cubic :: proc(t: ^testing.T) {
	p := Packed_Flat_Item{kind = PACKED_ART, qty = u32(Draw_Kind.Cubic), size_mm = {3e-9, 0}}
	testing.expect(t, !draw_valid(draw_unpack(p)))
	testing.expect(t, draw_record_valid(p))
	p.size_mm = {}
	testing.expect(t, !draw_record_valid(p))
}

draw_eval :: proc(c: Draw_Curve,t: f64) -> Vec2_f64 {
	switch c.kind {
	case .Line: return c.a+(c.b-c.a)*t
	case .Cubic: return cubic_bezier_eval(c.a,c.u,c.v,c.b,t)
	case .Arc,.Circle: return c.u+rotate_vec2_cw_deg(c.a-c.u,c.v.x*t*180/math.PI)
	}
	return {}
}

draw_near :: proc(c: Draw_Curve,p: Vec2_f64) -> f64 {
	switch c.kind {
	case .Line:
		d := c.b-c.a
		return clamp(draw_dot(p-c.a,d)/max(1e-20,draw_dot(d,d)),0.0,1.0)
	case .Arc,.Circle:
		a := draw_angle(p-c.u)-draw_angle(c.a-c.u)
		t := normalize_angle_2pi(c.v.x > 0 ? a : -a)/math.abs(c.v.x)
		if t <= 1 { return t }
		return draw_len(p-c.a) < draw_len(p-c.b) ? 0 : 1
	case .Cubic:
		// Bracket the nearest local minimum, then reuse one distance sample
		// per refinement. Squared lengths avoid two hypot calls per iteration.
		distance :: proc(c: Draw_Curve,p: Vec2_f64,t: f64) -> f64 {
			d := draw_eval(c,t)-p
			return draw_dot(d,d)
		}
		best,dist := f64(0),distance(c,p,0)
		for i in 1 ..= 16 {
			t := f64(i)/16
			if d := distance(c,p,t); d < dist { best,dist = t,d }
		}
		lo,hi := max(0.0,best-1.0/16),min(1.0,best+1.0/16)
		K :: 0.6180339887498949
		l,h := hi-K*(hi-lo),lo+K*(hi-lo)
		dl,dh := distance(c,p,l),distance(c,p,h)
		for _ in 0 ..< 38 {
			if dl < dh {
				hi,h,dh = h,l,dl
				l = hi-K*(hi-lo)
				dl = distance(c,p,l)
			} else {
				lo,l,dl = l,h,dh
				h = lo+K*(hi-lo)
				dh = distance(c,p,h)
			}
		}
		if dist <= min(dl,dh) { return best }
		return dl < dh ? l : h
	}
	return 0
}

draw_pose :: proc(vs: ^Vector_Space_State, it: ^Flat_Item, c: Draw_Curve, inverse := false) -> Draw_Curve {
	pos,deg := flat_item_world_pose(vs,it)
	center := pos+flat_item_local_size_mm(vs,it)*0.5
	r := c
	for ptr,i in ([4]^Vec2_f64{&r.a,&r.b,&r.u,&r.v}) {
		if i == 2 && c.kind == .Line || i == 3 && c.kind != .Cubic { break }
		ptr^ = inverse ? rotate_vec2_cw_deg(ptr^-center,-deg) : center+rotate_vec2_cw_deg(ptr^,deg)
	}
	return r
}

draw_match :: proc(it: ^Flat_Item, group: u32) -> bool {
	return it.kind == .Part && it.part_group_id == group && it.diff_kind != .Removed && !it.detached
}

// Items own geometry. Tools operate on a command-local list in drawing order.
draw_item :: proc(c: Draw_Curve,id: u32) -> Flat_Item {
	b := draw_bounds(c)
	return {id=id,kind=.Artwork,curve=c,selected=c.selected,pos_mm=b.min,size_mm=b.max-b.min,
	        parent_id=FLAT_ITEM_NONE,host_sheet_id=FLAT_ITEM_NONE,proj_id=PROJ_ID_NONE,
	        prev_proj_id=PROJ_ID_NONE,pending_proj_id=PROJ_ID_NONE,arrival_t=1}
}

draw_from_item :: proc(it: ^Flat_Item) -> Draw_Curve {
	c := it.curve
	c.selected = it.selected
	origin := draw_bounds(c).min
	if it.rot_deg == 0 && it.pos_mm == origin { return c }
	h := it.size_mm*0.5
	for ptr,i in ([4]^Vec2_f64{&c.a,&c.b,&c.u,&c.v}) {
		if i == 2 && c.kind == .Line || i == 3 && c.kind != .Cubic { break }
		ptr^ = it.pos_mm+h+rotate_vec2_cw_deg(ptr^-origin-h,it.rot_deg)
	}
	return c
}

draw_item_bounds :: proc(vs: ^Vector_Space_State,it: ^Flat_Item) -> (b: BBox2_f64,ok: bool) {
	c := draw_from_item(it)
	if c.group == 0 { return draw_bounds(c),true }
	for &part in vs.items {
		if !draw_match(&part,c.group) { continue }
		box := draw_bounds(draw_pose(vs,&part,c))
		bbox2_expand_point(&b,box.min,&ok)
		bbox2_expand_point(&b,box.max,&ok)
	}
	return
}

draw_collect :: proc(vs: ^Vector_Space_State) -> [dynamic]Draw_Curve {
	when ODIN_TEST { local_work.scans += 1 }
	out := make([dynamic]Draw_Curve,0,vector_space_count_kind(vs,.Artwork),context.temp_allocator)
	for &it in vs.items { if it.kind == .Artwork { append(&out,draw_from_item(&it)) } }
	return out
}

draw_commit :: proc(vs: ^Vector_Space_State,art: []Draw_Curve,slots: []int = nil) {
	j := 0
	for k in 0 ..< (slots != nil ? len(slots) : len(vs.items)) {
		i := slots != nil ? slots[k] : k
		it := &vs.items[i]
		if it.kind != .Artwork { continue }
		c := art[j]
		j += 1
		old := draw_from_item(it)
		if old == c { continue }
		vector_note_selection(vs,i)
		if !c.selected && vs.selected_item == it.id { vs.selected_item = FLAT_ITEM_NONE }
		if c.selected { vs.selected_item = it.id }
		old.targets = c.targets
		old.selected,old.nodes,old.layer = c.selected,c.nodes,c.layer
		if old == c {
			it.curve.targets = c.targets
			it.selected,it.curve.nodes,it.curve.layer = c.selected,c.nodes,c.layer
			continue
		}
		parent := it.parent_id
		vector_include_slot(&vs.pose_range,i)
		it^ = draw_item(c,it.id)
		it.parent_id = parent
	}
	for c in art[j:] {
		vs.next_item_id += 1
		append(&vs.items,draw_item(c,vs.next_item_id))
		if c.selected { vs.selected_item = vs.next_item_id }
	}
	if j < len(art) { vector_index_items(vs) }
}

draw_selected :: proc(vs: ^Vector_Space_State) -> bool {
	for it in vs.items { if it.kind == .Artwork && it.selected { return true } }
	return false
}

arrange_pick_artwork :: proc(app: ^App_State,p: Vec2_f64) -> (idx,part: int) {
	if app.draw.parts_only { return -1,-1 }
	return draw_pick(&app.vector_space,p,&app.vector_cache.artwork)
}

draw_pick :: proc(vs: ^Vector_Space_State,p: Vec2_f64,cache: ^Draw_Retained = nil) -> (idx,part: int) {
	idx,part = -1,-1
	best := 7.0/f64(max(vs.zoom,0.01))
	hit := -1
	candidates: []Path_Piece
	if cache != nil && draw_retained_valid(cache,vs) && !cache.dragging {
		pad := Vec2_f64{best,best}
		box := BBox2_f64{p-pad,p+pad}
		near := make([dynamic]Path_Piece,context.temp_allocator)
		visible := make([dynamic]int,context.temp_allocator)
		if cache.partitioned && !cache.holding_projection && !cache.awaiting_projection && !cache.projection_queued && len(cache.replica_bounds) > 0 {
			draw_extent_query(cache.replica_bounds[:],box,nil,&visible)
			for i in visible {
				ref := cache.replica_slots[i]
				append(&near,Path_Piece{curve=cache.replicas[i],source=ref.x,target=ref.y})
			}
			clear(&visible)
		}
		draw_extent_query(cache.extents[:],box,nil,&visible)
		slice.sort(visible[:])
		for i in visible { append(&near,Path_Piece{curve=draw_from_item(&vs.items[i]),source=i,target= -1}) }
		candidates = near[:]
	} else if len(vs.items) >= 256 || cache != nil && cache.last_valid {
		pad := Vec2_f64{best,best}
		box := BBox2_f64{p-pad,p+pad}
		near := make([dynamic]Path_Piece,context.temp_allocator)
		for &it, i in vs.items {
			if it.kind != .Artwork || it.curve.group != 0 { continue }
			curve := draw_from_item(&it)
			if draw_overlaps(draw_bounds(curve), box) {
				append(&near, Path_Piece{curve=curve, source=i, target=-1})
			}
		}
		candidates = near[:]
	} else { candidates = path_display(vs) }
	for piece in candidates {
		d := draw_len(draw_eval(piece.curve,draw_near(piece.curve,p))-p)
		if d <= best { hit,part,best = piece.source,piece.target,d }
	}
	if hit >= 0 {
		idx = 0
		for it in vs.items[:hit] { if it.kind == .Artwork { idx += 1 } }
	}
	return
}

// Imported contours are read through the same adapter for snapping and copying.
draw_contours :: proc(vs: ^Vector_Space_State,it: ^Flat_Item, out: ^[dynamic]Draw_Curve,closed_only := false,layer := Proj_Layer.Cut,complete: ^bool = nil,snap := Vec2_f64{},radius := 0.0) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp,it.proj_id)
	if slot < 0 { return }
	b := pp.bboxes[slot]
	pos,deg := flat_item_world_pose(vs,it)
	local: Vec2_f64
	if radius > 0 { local = snap_local_mouse(snap-pos-(b.max-b.min)*0.5,deg,b) }
	ls := pp.loop_start[slot]
	for lp in pp.loops[ls:ls+pp.loop_count[slot]] {
		if closed_only && (lp.is_open != 0 || Proj_Layer(lp.layer) != layer) { continue }
		for seg in pp.segs[lp.seg_start:lp.seg_start+lp.seg_count] {
			if radius > 0 && Proj_Seg_Kind(seg.kind) == .Line && snap_line_outside(local,seg.p0,seg.p1,radius+1e-8) { continue }
			c := Draw_Curve{layer=Proj_Layer(lp.layer),a=flat_map_point_sheet_mm(pos,deg,b,seg.p0),b=flat_map_point_sheet_mm(pos,deg,b,seg.p1)}
			switch Proj_Seg_Kind(seg.kind) {
			case .Line:
			case .Arc,.Circle:
				c.u = flat_map_point_sheet_mm(pos,deg,b,seg.center)
				if Proj_Seg_Kind(seg.kind) == .Circle {
					c.kind = .Circle
					c.a = c.u+Vec2_f64{seg.radius,0}
					c.b,c.v.x = c.a,2*math.PI
				} else {
					c.kind = .Arc
					c.v.x = seg.is_ccw != 0 ? -normalize_angle_2pi(seg.end_angle-seg.start_angle) : normalize_angle_2pi(seg.start_angle-seg.end_angle)
				}
			case .Cubic_Bezier:
				c.kind = .Cubic
				c.u,c.v = flat_map_point_sheet_mm(pos,deg,b,seg.c1),flat_map_point_sheet_mm(pos,deg,b,seg.c2)
			case .Polyline:
				// The hit tester may have an analytic ellipse behind this polyline.
				if complete != nil { complete^ = false }
				for j in 0 ..< int(seg.pt_count) {
					k := int(seg.pt_start)+j
					c.b = flat_map_point_sheet_mm(pos,deg,b,{pp.pts_x[k],pp.pts_y[k]})
					if j > 0 && draw_valid(c) { append(out,c) }
					c.a = c.b
				}
				continue
			}
			if draw_valid(c) { append(out,c) }
			else if complete != nil { complete^ = false }
		}
	}
}

// Resolve hover and commit with the same screen tolerance. Edges take
// priority over material, including on the empty side of a hole.
draw_pick_contours :: proc(app: ^App_State,p: Vec2_f64) -> []Draw_Curve {
	vs := &app.vector_space
	pad := 6.0/f64(max(vs.zoom,0.01))
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	for i := len(vs.items)-1; i >= 0; i -= 1 {
		it := vs.items[i]
		if it.kind != .Part { continue }
		_,it.proj_id = flat_visible_projections(&it,app.diff.active,app.diff.mode)
		if it.proj_id == PROJ_ID_NONE { continue }
		pos,_ := flat_item_world_pose(vs,&it)
		half := flat_item_local_size_mm(vs,&it)*0.5
		if draw_len(p-pos-half) > draw_len(half)+pad { continue }
		clear(&edges)
		draw_contours(vs,&it,&edges)
		best,hit := pad,-1
		for c,j in edges {
			if d := draw_len(draw_eval(c,draw_near(c,p))-p); d <= best { best,hit = d,j }
		}
		if hit >= 0 {
			ids := path_ids(edges[:])
			n := 0
			for c,j in edges {
				if ids[j] == ids[hit] { edges[n] = c; n += 1 }
			}
			return edges[:n]
		}
		if part_contour_hit(vs,&it,{p,p},true,true) { return edges[:] }
	}
	return nil
}

draw_snap :: proc(vs: ^Vector_Space_State,p: Vec2_f64,editing := false,cache: ^Draw_Retained = nil) -> Vec2_f64 {
	best := 10.0/f64(max(vs.zoom,0.01))
	edge := best
	feature,nearest: Vector_Snap
	if vs.warp.owner != 0 {
		for i in 0 ..< warp_count(&vs.warp.mesh) {
			if !vs.warp.selected[i] { snap_candidate(&feature,p,warp_control(&vs.warp,i),&best) }
		}
	}
	curves := make([dynamic]Draw_Curve,0,32,context.temp_allocator)
	pad := Vec2_f64{best,best}
	box := BBox2_f64{p-pad,p+pad}
	slots := make([dynamic]int,context.temp_allocator)
	// Repartitioning for a drag does not invalidate the committed snap index.
	indexed := editing && cache != nil && draw_retained_valid(cache,vs)
	if vs.warp.owner == 0 {
		if indexed {
			draw_extent_query(cache.extents[:],box,nil,&slots)
			draw_extent_query(cache.controls[:],box,nil,&slots)
			draw_extent_query(cache.placements[:],box,nil,&slots)
			if cache.dragging {
				for slot in cache.slots { if vs.items[slot].kind == .Artwork { append(&slots,slot) } }
			}
			resize(&slots,len(draw_unique_slots(slots[:])))
			copies := make([dynamic]int,context.temp_allocator)
			if cache.partitioned && !cache.holding_projection && !cache.node_project && !cache.awaiting_projection && !cache.projection_queued {
				draw_extent_query(cache.replica_bounds[:],box,nil,&copies)
			}
			for i in copies {
				slot := cache.replica_slots[i].x
				if slot < len(vs.items) && vs.items[slot].curve.nodes == 0 { append(&curves,cache.replicas[i]) }
			}
		} else if !editing || cache == nil {
			for piece in path_display(vs) {
				if editing && (vs.items[piece.source].curve.nodes != 0 || piece.origin == piece.target) { continue }
				append(&curves,piece.curve)
			}
		}
	} else if indexed {
		draw_extent_query(cache.extents[:],box,nil,&slots)
		draw_extent_query(cache.placements[:],box,nil,&slots)
		slice.sort(slots[:])
	}
	for k := 0; k < (indexed ? len(slots) : len(vs.items)); k += 1 {
		if !indexed && vs.warp.owner != 0 && k == vs.warp.first && vs.warp.end > k { k = vs.warp.end-1; continue }
		it := &vs.items[indexed ? slots[k] : k]
		if vs.warp.owner != 0 && it.parent_id == vs.warp.owner { continue }
		if editing && it.kind == .Artwork && it.curve.group == 0 {
			c := draw_from_item(it)
			if c.nodes != 0 {
				for pt,j in draw_points(c) {
					if draw_node_allowed(c,j,1) && c.nodes & (u8(1)<<uint(j)) == 0 { snap_candidate(&feature,p,pt,&best) }
				}
			} else { append(&curves,c) }
		}
		if it.kind != .Part { continue }
		pos,_ := flat_item_world_pose(vs,it)
		h := flat_item_local_size_mm(vs,it)*0.5
		if draw_len(p-pos-h) <= draw_len(h)+best { draw_contours(vs,it,&curves,snap=p,radius=best) }
	}
	for c in curves {
		snap_candidate(&feature,p,c.a,&best)
		snap_candidate(&feature,p,c.b,&best)
		snap_candidate(&feature,p,draw_eval(c,0.5),&best)
		if c.kind == .Circle { snap_candidate(&feature,p,c.u,&best) }
		snap_candidate(&nearest,p,draw_eval(c,draw_near(c,p)),&edge)
	}
	if feature.found { return feature.hit }
	return nearest.found ? nearest.hit : p
}

draw_three :: proc(a,b,c: Vec2_f64) -> (Vec2_f64,bool) {
	u,v := b-a,c-a
	k := 2*draw_cross(u,v)
	if math.abs(k) < 1e-10 { return {},false }
	return a+(draw_perp(u)*draw_dot(v,v)-draw_perp(v)*draw_dot(u,u))/k,true
}

// Orthogonal projection keeps the locked coordinate stable when the mouse
// moves across a guide. Use exact axes and equal diagonal components.
draw_lock_delta :: proc(d: Vec2_f64) -> Vec2_f64 {
	x,y := math.abs(d.x),math.abs(d.y)
	tan_half :: 0.41421356237309505 // tan(22.5 degrees)
	if y <= tan_half*x { return {d.x,0} }
	if x <= tan_half*y { return {0,d.y} }
	h := (x+y)*0.5
	return {d.x < 0 ? -h : h,d.y < 0 ? -h : h}
}

draw_on_ray :: proc(hit,d: Vec2_f64) -> bool {
	return draw_dot(hit,d) > 0 && math.abs(draw_cross(hit,d)) <= 1e-9*draw_len(d)
}

draw_placement :: proc(vs: ^Vector_Space_State,s: ^Draw_State,raw,delta: Vec2_f64,constrain,free: bool) -> (p,drag,origin: Vec2_f64,guides: bool) {
	p,drag,origin = raw,delta,s.p
	if s.tool == .Pen && s.pressed {
		p = s.pen_node
		if constrain && s.mode != 2 { drag,origin,guides = draw_lock_delta(delta),p,true }
		return
	}
	if constrain && s.count > 0 {
		#partial switch s.tool {
		case .Line,.Pen,.Mirror,.Circle,.Arc:
			if s.count == 2 && (s.tool == .Circle || s.tool == .Arc && s.mode == 1) { origin = s.q }
		case .Rectangle:
			d := raw-origin
			if s.mode != 3 {
				h := max(math.abs(d.x),math.abs(d.y))
				p = origin+Vec2_f64{d.x < 0 ? -h : h,d.y < 0 ? -h : h}
				guides = true
				return
			}
			if s.count == 2 {
				h := draw_perp(s.q-s.p)
				p = s.q+(draw_dot(d,h) < 0 ? -h : h)
				return
			}
		case: return
		}
		guides = true
		d := draw_lock_delta(raw-origin)
		p = origin+d
		if !free && d != {} {
			hit := draw_snap(vs,p)-origin
			if draw_on_ray(hit,d) {
				p = origin+draw_lock_delta(hit)
			}
		}
	} else if !free && s.tool != .Trim && s.tool != .Extend && s.tool != .Nodes && s.tool != .Offset && s.tool != .Contours && s.tool != .Profile {
		p = draw_snap(vs,raw)
	}
	if constrain && s.tool == .Pen && s.mode != 2 { drag = draw_lock_delta(delta) }
	return
}

// Construction is pure so previews, clicks and scripts use the same solver.
draw_construct :: proc(s: Draw_State,p,drag: Vec2_f64) -> (out: [4]Draw_Curve,n: int) {
	if s.count == 0 { return }
	a,b := s.p,p
	c := Draw_Curve{a=a,b=b,layer=s.layer}
	#partial switch s.tool {
	case .Line:
		if s.mode == 2 { c.a = 2*a-b }
	case .Pen:
		c.kind,c.u,c.v = .Cubic,s.handle,b-drag
		if s.mode != 1 { c.v = b }
	case .Rectangle:
		if s.mode == 2 { a = 2*a-b }
		u,v := Vec2_f64{b.x-a.x,0},Vec2_f64{0,b.y-a.y}
		if s.mode == 3 {
			if s.count == 1 { return }
			u = s.q-a
			h := draw_perp(u)
			if draw_len(h) < 1e-8 { return }
			v = h*(draw_dot(p-a,h)/draw_dot(h,h))
		}
		if min(draw_len(u),draw_len(v)) < 1e-8 { return }
		points := [4]Vec2_f64{a,a+u,a+u+v,a+v}
		for x,i in points { out[i] = {a=x,b=points[(i+1)%4],layer=s.layer} }
		n = 4
		return
	case .Circle:
		c.kind,c.u,c.a,c.b,c.v.x = .Circle,a,b,b,2*math.PI
		if s.mode == 2 { c.u = (a+b)*0.5 }
		if s.mode == 3 {
			if s.count == 1 { return }
			center,ok := draw_three(a,s.q,b)
			if !ok { return }
			c.u = center
		}
	case .Arc:
		if s.count < 2 { return }
		c.kind,c.u,c.a = .Arc,a,s.q
		if s.mode == 1 {
			center,ok := draw_three(a,s.q,b)
			if !ok { return }
			c.u,c.a,b = center,a,s.q
		}
		if draw_len(b-c.u) < 1e-8 { return }
		start := draw_angle(c.a-c.u)
		c.v.x = normalize_angle_2pi(draw_angle(b-c.u)-start)
		if s.mode == 3 || (s.mode == 1 && normalize_angle_2pi(draw_angle(p-c.u)-start) > c.v.x) { c.v.x -= 2*math.PI }
		c.b = draw_eval(c,1)
	case: return
	}
	if draw_valid(c) { out[0],n = c,1 }
	return
}

draw_sub :: proc(c: Draw_Curve,l,h: f64) -> Draw_Curve {
	r := c
	r.a,r.b = draw_eval(c,l),draw_eval(c,h)
	switch c.kind {
	case .Line:
	case .Circle,.Arc:
		r.kind,r.v.x = .Arc,c.v.x*(h-l)
	case .Cubic:
		for t,i in ([2]f64{l,h}) {
			v := (c.u-c.a)*((1-t)*(1-t))+(c.v-c.u)*(2*t*(1-t))+(c.b-c.v)*(t*t)
			if i == 0 { r.u = r.a+v*(h-l) } else { r.v = r.b-v*(h-l) }
		}
	}
	return r
}

draw_bounds :: proc(c: Draw_Curve) -> BBox2_f64 {
	b: BBox2_f64
	init := false
	switch c.kind {
	case .Line:
		bbox2_expand_point(&b,c.a,&init)
		bbox2_expand_point(&b,c.b,&init)
	case .Cubic: bbox2_expand_cubic_bezier(&b,c.a,c.u,c.v,c.b,&init)
	case .Circle:
		r := draw_len(c.a-c.u)
		b = {c.u-Vec2_f64{r,r},c.u+Vec2_f64{r,r}}
	case .Arc:
		start := draw_angle(c.a-c.u)
		bbox2_expand_arc(&b,c.u,draw_len(c.a-c.u),start,start+c.v.x,c.v.x>0,&init)
	}
	return b
}

// Exact intersections for round contours avoid repeated roots at tangencies.
draw_round_roots :: proc(a,b: Draw_Curve,lo,hi: f64,ts: ^[dynamic]f64) {
	points: [2]Vec2_f64
	if a.kind == .Line || b.kind == .Line {
		line,rim := a,b
		if b.kind == .Line { line,rim = b,a }
		d := line.b-line.a
		length := draw_len(d)
		if length < 1e-12 { return }
		u := d/length
		foot := line.a+u*draw_dot(rim.u-line.a,u)
		h2 := draw_dot(rim.a-rim.u,rim.a-rim.u)-draw_dot(foot-rim.u,foot-rim.u)
		if h2 < -1e-10 { return }
		v := u*math.sqrt(max(f64(0),h2))
		points = {foot+v,foot-v}
	} else {
		v := b.u-a.u
		d := draw_len(v)
		if d < 1e-12 { return }
		r,s := draw_len(a.a-a.u),draw_len(b.a-b.u)
		x := (r*r-s*s+d*d)/(2*d)
		h2 := r*r-x*x
		if h2 < -1e-10 { return }
		foot := a.u+v*(x/d)
		off := draw_perp(v)*(math.sqrt(max(f64(0),h2))/d)
		points = {foot+off,foot-off}
	}
	for pt,i in points {
		if i == 1 && pt == points[0] { break }
		t := draw_near(a,pt)
		if draw_len(draw_eval(a,t)-pt) < 1e-7 && draw_len(draw_eval(b,draw_near(b,pt))-pt) < 1e-7 {
			append(ts,lo+(hi-lo)*t)
		}
	}
}

// Subdivide parameter intervals only where their exact bounds overlap.
// This also handles cubic intersections without a display-resolution dependency.
draw_roots :: proc(a,b: Draw_Curve,lo,hi: f64,ts: ^[dynamic]f64,depth := 0) {
	if depth == 0 {
		// Coincident paths have no isolated intersection to trim against.
		if (a.kind == .Arc || a.kind == .Circle) && (b.kind == .Arc || b.kind == .Circle) &&
		   a.u == b.u && math.abs(draw_len(a.a-a.u)-draw_len(b.a-b.u)) < 1e-9 { return }
		if a.kind == .Cubic && b.kind == .Cubic &&
		   ((a.a == b.a && a.b == b.b && a.u == b.u && a.v == b.v) ||
		    (a.a == b.b && a.b == b.a && a.u == b.v && a.v == b.u)) { return }
	}
	if len(ts^) > 128 { return }
	x,y := draw_bounds(a),draw_bounds(b)
	if x.max.x < y.min.x-1e-9 || x.min.x > y.max.x+1e-9 || x.max.y < y.min.y-1e-9 || x.min.y > y.max.y+1e-9 { return }
	if a.kind == .Line && b.kind == .Line {
		u,v := a.b-a.a,b.b-b.a
		d := draw_cross(u,v)
		if math.abs(d) < 1e-12 { return }
		t,s := draw_cross(b.a-a.a,v)/d,draw_cross(b.a-a.a,u)/d
		if t >= 0 && t <= 1 && s >= 0 && s <= 1 { append(ts,lo+(hi-lo)*t) }
		return
	}
	if a.kind != .Cubic && b.kind != .Cubic { draw_round_roots(a,b,lo,hi,ts); return }
	w,h := draw_len(x.max-x.min),draw_len(y.max-y.min)
	if depth >= 80 || max(w,h) < 1e-8 { append(ts,(lo+hi)*0.5); return }
	if w >= h {
		draw_roots(draw_sub(a,0,0.5),b,lo,(lo+hi)*0.5,ts,depth+1)
		draw_roots(draw_sub(a,0.5,1),b,(lo+hi)*0.5,hi,ts,depth+1)
	} else {
		draw_roots(a,draw_sub(b,0,0.5),lo,hi,ts,depth+1)
		draw_roots(a,draw_sub(b,0.5,1),lo,hi,ts,depth+1)
	}
}

draw_trim :: proc(art: ^[dynamic]Draw_Curve,i: int,p: Vec2_f64,mode: int,extend: bool) -> bool {
	c := art^[i]
	t := draw_near(c,p)
	ts := make([dynamic]f64,0,16,context.temp_allocator)
	start := mode == 2 || (mode == 1 && t < 0.5)
	lo,hi := f64(0),f64(1)
	if extend {
		if c.kind == .Circle { return false }
		len_t := f64(2)
		if c.kind == .Arc { len_t = 2*math.PI/math.abs(c.v.x)-1 }
		if c.kind == .Line {
			for other in art^ {
				box := draw_bounds(other)
				len_t = max(len_t,1+(draw_len(box.min-c.a)+draw_len(box.max-box.min))/draw_len(c.b-c.a))
			}
		}
		if start { lo,hi = -len_t,0 } else { lo,hi = 1,1+len_t }
	}
	if mode != 3 || extend {
		span := draw_sub(c,lo,hi)
		roots := make([dynamic]f64,0,16,context.temp_allocator)
		for other,j in art^ {
			if i == j || other.group != c.group { continue }
			clear(&roots)
			draw_roots(span,other,lo,hi,&roots)
			append(&ts,..roots[:])
		}
		slice.sort(ts[:])
		unique := 0
		for k in ts {
			if unique == 0 || k-ts[unique-1] > 1e-8 {
				ts[unique] = k
				unique += 1
			}
		}
		resize(&ts,unique)
	}
	if extend {
		end := start ? lo-1 : hi+1
		for k in ts {
			if start && k < -1e-8 { end = max(end,k) }
			if !start && k > 1+1e-8 { end = min(end,k) }
		}
		if end < lo || end > hi { return false }
		r := start ? draw_sub(c,end,1) : draw_sub(c,0,end)
		if !draw_valid(r) { return false }
		art^[i] = r
		return true
	}
	if mode == 3 {
		if t <= 1e-8 || t >= 1-1e-8 { return false }
		lo,hi = t,t
	} else {
		for k in ts {
			if k < t { lo = max(lo,k) } else { hi = min(hi,k) }
		}
		if c.kind == .Circle {
			if len(ts) < 2 { return false }
			if lo == 0 { lo = ts[len(ts)-1]-1 }
			if hi == 1 { hi = ts[0]+1 }
			if hi-lo >= 1-1e-8 { return false }
			r := mode == 2 ? draw_sub(c,lo,hi) : draw_sub(c,hi,1+lo)
			if !draw_valid(r) { return false }
			art^[i] = r
			return true
		}
		if lo < 1e-8 && hi > 1-1e-8 { return false }
	}
	if mode == 2 {
		r := draw_sub(c,lo,hi)
		if !draw_valid(r) { return false }
		art^[i] = r
	} else if lo <= 1e-8 { art^[i] = draw_sub(c,hi,1) }
	else {
		art^[i] = draw_sub(c,0,lo)
		if hi < 1-1e-8 { append(art,draw_sub(c,hi,1)) }
	}
	return true
}

draw_mirror :: proc(c: Draw_Curve,a,d: Vec2_f64) -> Draw_Curve {
	r := c
	for ptr,i in ([4]^Vec2_f64{&r.a,&r.b,&r.u,&r.v}) {
		if i == 2 && c.kind == .Line || i == 3 && c.kind != .Cubic { break }
		v := ptr^-a
		ptr^ = a+d*(2*draw_dot(v,d)/draw_dot(d,d))-v
	}
	if c.kind == .Arc || c.kind == .Circle { r.v.x = -r.v.x }
	r.nodes,r.targets,r.warp_output = 0,0,false
	return r
}

draw_normal :: proc(c: Draw_Curve,t: f64) -> Vec2_f64 {
	d := c.b-c.a
	switch c.kind {
	case .Line:
	case .Arc,.Circle:
		d = draw_perp(draw_eval(c,t)-c.u)*c.v.x
	case .Cubic:
		d = (c.u-c.a)*((1-t)*(1-t))+(c.v-c.u)*(2*t*(1-t))+(c.b-c.v)*(t*t)
		if draw_len(d) < 1e-12 {
			d = t < 0.5 ? c.v-c.a : c.b-c.u
			if draw_len(d) < 1e-12 { d = c.b-c.a }
		}
	}
	return draw_perp(d)/max(1e-14,draw_len(d))
}

draw_offset :: proc(c: Draw_Curve,distance: f64) -> Draw_Curve {
	r := c
	if c.kind == .Circle || c.kind == .Arc {
		f := 1-(c.v.x > 0 ? distance : -distance)/draw_len(c.a-c.u)
		if f <= 0 { return {} }
		r.a,r.b = c.u+(c.a-c.u)*f,c.u+(c.b-c.u)*f
	} else {
		r.a += draw_normal(c,0)*distance
		r.b += draw_normal(c,1)*distance
		if c.kind == .Cubic {
			// Fit the two interior controls to samples on the parallel curve.
			x := (draw_eval(c,1.0/3)+draw_normal(c,1.0/3)*distance)*27-8*r.a-r.b
			y := (draw_eval(c,2.0/3)+draw_normal(c,2.0/3)*distance)*27-r.a-8*r.b
			r.u,r.v = (2*x-y)/18,(2*y-x)/18
		}
	}
	return r
}

draw_reverse :: proc(c: Draw_Curve) -> Draw_Curve {
	r := c
	r.a,r.b = c.b,c.a
	if c.kind == .Cubic { r.u,r.v = c.v,c.u }
	if c.kind == .Arc || c.kind == .Circle { r.v.x = -c.v.x }
	return r
}

// Each endpoint references its mate by twice the segment index plus the end bit.
// An ambiguous branch has no unique offset side.
draw_links :: proc(src: []Draw_Curve,group := u32(0),pair_only := false) -> (links: []int,ok: bool) {
	links = make([]int,2*len(src),context.temp_allocator)
	for &k in links { k = -1 }
	ends := make(map[[2]i64]int,2*len(src),context.temp_allocator)
	ok = true
	for c,i in src {
		if c.group != group || c.kind == .Circle { continue }
		for pt,j in ([2]Vec2_f64{c.a,c.b}) {
			k := 2*i+j
			key := [2]i64{i64(math.round(pt.x*1e6)),i64(math.round(pt.y*1e6))}
			if prev,found := ends[key]; found {
				if links[prev] < 0 {
					links[k],links[prev] = prev,k
					if pair_only { delete_key(&ends,key) }
				} else {
					// Keep a ring for connected selection at a branch.
					links[k],links[prev] = links[prev],k
					ok = false
				}
			} else { ends[key] = k }
		}
	}
	return links,ok
}

draw_offset_piece :: proc(c: Draw_Curve,d: f64,out: ^[dynamic]Draw_Curve,depth := 0) -> bool {
	r := draw_offset(c,d)
	if !draw_valid(r) { return false }
	if c.kind == .Cubic {
		for i in 1 ..< 8 {
			t := f64(i)/8
			err := draw_len(draw_eval(r,t)-draw_eval(c,t)-draw_normal(c,t)*d)
			if err <= NURBS_CHORD_TOL_MM*0.5 { continue }
			if depth >= 12 { return false }
			return draw_offset_piece(draw_sub(c,0,0.5),d,out,depth+1) &&
			       draw_offset_piece(draw_sub(c,0.5,1),d,out,depth+1)
		}
	}
	append(out,r)
	return true
}

draw_offset_join :: proc(a,b: ^Draw_Curve,corner: Vec2_f64,d: f64,extra: ^[dynamic]Draw_Curve,style: Draw_Join) -> bool {
	if draw_len(a.b-b.a) < OFFSET_JOIN_TOL {
		a.b,b.a = (a.b+b.a)*0.5,(a.b+b.a)*0.5
		return true
	}
	// Use the actual radial directions. Fitted cubic tangents can point
	// backwards at a fold and give an incorrect sweep at a sharp corner.
	u,v := (a.b-corner)/d,(b.a-corner)/d
	turn := draw_cross(u,v)
	if a.kind == .Line && b.kind == .Line && math.abs(turn) > 1e-10 && turn*d > 0 {
		da,db := a.b-a.a,b.b-b.a
		hit := a.b+da*(draw_cross(b.a-a.b,db)/draw_cross(da,db))
		if draw_len(hit-corner) <= math.abs(d)*8 {
			if draw_dot(hit-a.a,da) <= 0 || draw_dot(b.b-hit,db) <= 0 { return false }
			a.b,b.a = hit,hit
			return true
		}
	}
	if turn*d < 0 {
		join := Draw_Curve{kind=.Arc,a=a.b,b=b.a,u=corner,layer=a.layer,selected=true,compound=a.compound,island=a.island}
		join.v.x = math.atan2(turn,draw_dot(u,v))
		// Limit the miter to eight radii at near-reversals.
		if style == .Corner && 1+draw_dot(u,v) >= 2.0/(8*8) {
			// Meet the two endpoint tangents. Extend lines directly, but
			// keep the radius and control points of curved spans intact.
			hit := corner+(u+v)*(d/(1+draw_dot(u,v)))
			join.kind,join.u,join.v = .Line,{},{}
			if a.kind == .Line { a.b = hit }
			else {
				join.b = hit
				if draw_valid(join) { append(extra,join) }
			}
			if b.kind == .Line { b.a = hit }
			else {
				join.a,join.b = hit,b.a
				if draw_valid(join) { append(extra,join) }
			}
			return true
		}
		if style == .Bevel { join.kind,join.u,join.v = .Line,{},{} }
		if !draw_valid(join) { return false }
		append(extra,join)
		return true
	}
	// An inside corner ends at the closest actual intersection.
	ts := make([dynamic]f64,context.temp_allocator)
	draw_roots(a^,b^,0,1,&ts)
	t := f64(0)
	for k in ts { t = max(t,k) }
	if t <= 1e-8 { return false }
	hit := draw_eval(a^,t)
	q := draw_near(b^,hit)
	if q >= 1-1e-8 || draw_len(draw_eval(b^,q)-hit) > 1e-5 { return false }
	a^,b^ = draw_sub(a^,0,t),draw_sub(b^,q,1)
	b.a = hit
	return draw_valid(a^) && draw_valid(b^)
}

OFFSET_JOIN_TOL :: 1e-5

// Bound the work at nearly coincident imported cubics. Chords bracket
// intersection candidates, then Newton steps recover both curve parameters.
Draw_Chord :: struct { p: Vec2_f64, t: f64 }

draw_chords :: proc(c: Draw_Curve,lo,hi: f64,out: ^[dynamic]Draw_Chord,depth := 0) {
	if depth < 12 && c.kind == .Cubic &&
	   max(point_to_segment_dist2d(c.u,c.a,c.b),point_to_segment_dist2d(c.v,c.a,c.b)) > 0.002 {
		mid := (lo+hi)*0.5
		draw_chords(draw_sub(c,0,0.5),lo,mid,out,depth+1)
		draw_chords(draw_sub(c,0.5,1),mid,hi,out,depth+1)
	} else { append(out,Draw_Chord{c.b,hi}) }
}

draw_velocity :: proc(c: Draw_Curve,t: f64) -> Vec2_f64 {
	if c.kind == .Line { return c.b-c.a }
	return 3*((c.u-c.a)*((1-t)*(1-t))+(c.v-c.u)*(2*t*(1-t))+(c.b-c.v)*(t*t))
}

draw_chord_roots :: proc(a,b: Draw_Curve,x,y: []Draw_Chord,ts,us: ^[dynamic]f64) {
	for i in 1 ..< len(x) {
		p,q := x[i-1],x[i]
		for j in 1 ..< len(y) {
			r,s := y[j-1],y[j]
			if min(p.p.x,q.p.x) > max(r.p.x,s.p.x) || max(p.p.x,q.p.x) < min(r.p.x,s.p.x) ||
			   min(p.p.y,q.p.y) > max(r.p.y,s.p.y) || max(p.p.y,q.p.y) < min(r.p.y,s.p.y) { continue }
			v,w := q.p-p.p,s.p-r.p
			d := draw_cross(v,w)
			if math.abs(d) < 1e-16 { continue }
			t,u := draw_cross(r.p-p.p,w)/d,draw_cross(r.p-p.p,v)/d
			if min(t,u) < -1e-9 || max(t,u) > 1+1e-9 { continue }
			t,u = p.t+t*(q.t-p.t),r.t+u*(s.t-r.t)
			for _ in 0 ..< 8 {
				err := draw_eval(b,u)-draw_eval(a,t)
				if draw_dot(err,err) < 1e-16 {
					if t > 1e-9 && t < 1-1e-9 { append(ts,t) }
					if u > 1e-9 && u < 1-1e-9 { append(us,u) }
					break
				}
				v,w = draw_velocity(a,t),draw_velocity(b,u)
				d = draw_cross(v,w)
				if math.abs(d) < 1e-16 { break }
				t += draw_cross(err,w)/d
				u += draw_cross(err,v)/d
				if min(t,u) < 0 || max(t,u) > 1 { break }
			}
		}
	}
}

// Broad phase once for the whole offset. Never recursively intersect an
// adjacent pair of tangent cubic pieces merely to rediscover their joint.
draw_offset_crosses :: proc(path: []Draw_Curve,splits: [][dynamic]f64 = nil,profile := false,cancel: ^bool = nil) -> bool {
	found := false
	Extent :: struct { box: BBox2_f64, index: int }
	order := make([]Extent,len(path),context.temp_allocator)
	chords := make([dynamic]Draw_Chord,context.temp_allocator)
	start := make([]int,len(path)+1,context.temp_allocator)
	for c,i in path {
		start[i] = len(chords)
		if profile && (c.kind == .Line || c.kind == .Cubic) {
			append(&chords,Draw_Chord{c.a,0})
			draw_chords(c,0,1,&chords)
		}
		order[i] = {draw_bounds(c),i}
		if c.kind != .Cubic { continue }
		// Divide B(t)-B(s) by t-s, then solve for t+s and t*s.
		a := c.b-c.a+3*(c.u-c.v)
		b := 3*(c.a-2*c.u+c.v)
		v := 3*(c.u-c.a)
		det := draw_cross(a,b)
		if math.abs(det) < 1e-14 { continue }
		sum := -draw_cross(a,v)/det
		if sum <= 0 || sum >= 2 { continue }
		disc := -3*sum*sum-4*draw_dot(a,b*sum+v)/draw_dot(a,a)
		if disc <= 1e-14 { continue }
		lo,hi := (sum-math.sqrt(disc))*0.5,(sum+math.sqrt(disc))*0.5
		if lo <= 1e-9 || hi >= 1-1e-9 { continue }
		if splits == nil { return true }
		append(&splits[i],lo,hi)
		found = true
	}
	start[len(path)] = len(chords)
	slice.sort_by(order,proc(a,b: Extent) -> bool { return a.box.min.x < b.box.min.x })
	tree := make([]Draw_Extent,len(order),context.temp_allocator)
	for e,i in order { tree[i] = {box=e.box,slot=i} }
	if len(tree)>0 { draw_extent_build(tree) }
	nearby := make([dynamic]int,context.temp_allocator)
	roots := make([dynamic]f64,context.temp_allocator)
	for x,i in order {
		if clip_stop(cancel) { return false }
		clear(&nearby)
		draw_extent_query(tree,x.box,nil,&nearby)
		for j in nearby {
			if j<=i { continue }
			y := order[j]
			a,b := path[x.index],path[y.index]
			if profile {
				for pair in ([2][2]int{{x.index,y.index},{y.index,x.index}}) {
					c,f := path[pair.x],path[pair.y]
					if f.kind == .Circle { continue }
					for pt in ([2]Vec2_f64{f.a,f.b}) {
						if pt == c.a || pt == c.b { continue }
						bounds := pair.x==x.index ? x.box : y.box
						if pt.x<bounds.min.x || pt.y<bounds.min.y || pt.x>bounds.max.x || pt.y>bounds.max.y { continue }
						t := draw_near(c,pt)
						if t > 0 && t < 1 && draw_len(draw_eval(c,t)-pt) < 1e-7 { append(&splits[pair.x],t) }
					}
				}
			}
			if profile && (a.kind == .Cubic || b.kind == .Cubic) &&
			   start[x.index+1] > start[x.index] && start[y.index+1] > start[y.index] {
				draw_chord_roots(a,b,chords[start[x.index]:start[x.index+1]],chords[start[y.index]:start[y.index+1]],&splits[x.index],&splits[y.index])
				continue
			}
			if (!profile || (a.kind == .Line && b.kind == .Line)) &&
			   min(draw_len(a.a-b.a),draw_len(a.b-b.a),draw_len(a.a-b.b),draw_len(a.b-b.b)) < 1e-7 { continue }
			clear(&roots)
			draw_roots(a,b,0,1,&roots)
			if len(roots) == 0 { continue }
			if splits == nil { return true }
			found = true
			for t in roots {
				append(&splits[x.index],t)
				append(&splits[y.index],draw_near(b,draw_eval(a,t)))
			}
		}
	}
	return found
}

// A concave corner may swallow several fitted pieces. Resolve all crossings
// together, retaining the analytic subcurves exposed at the requested distance.
draw_clean_parallel :: proc(src,path: []Draw_Curve,d: f64,splits: [][dynamic]f64) -> []Draw_Curve {
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	boxes := make([]BBox2_f64,len(src),context.temp_allocator)
	for c,i in src { boxes[i] = draw_bounds(c) }
	radius := math.abs(d)-min(math.abs(d)*0.001,NURBS_CHORD_TOL_MM*0.5)
	for c,i in path {
		ts := splits[i]
		slice.sort(ts[:])
		lo := f64(0)
		for j in 0 ..= len(ts) {
			hi := j == len(ts) ? f64(1) : ts[j]
			if hi-lo < 1e-9 { continue }
			piece := path_interval(c,lo,hi)
			lo = hi
			if !draw_valid(piece) { continue }
			p := draw_eval(piece,0.5)
			keep := true
			for s,k in src {
				b := boxes[k]
				if p.x < b.min.x-radius || p.x > b.max.x+radius || p.y < b.min.y-radius || p.y > b.max.y+radius { continue }
				near := draw_eval(s,draw_near(s,p))
			if draw_len(p-near) < radius {
				// A bevel intentionally cuts inside the radius of its own vertex.
				if c.kind == .Line && math.abs(draw_len(c.a-near)-math.abs(d)) < OFFSET_JOIN_TOL &&
				   math.abs(draw_len(c.b-near)-math.abs(d)) < OFFSET_JOIN_TOL { continue }
				keep = false
				break
			}
			}
			if keep { append(&out,piece) }
		}
	}
	return out[:]
}

// Canonicalize only generated endpoints, leaving the source untouched.
// Neighboring cells matter when an intersection straddles a rounding boundary.
draw_weld_offset :: proc(path: []Draw_Curve,closed: bool) -> []Draw_Curve {
	points := make(map[[2]i64]Vec2_f64,2*len(path),context.temp_allocator)
	n := 0
	for &c in path {
		if c.kind != .Circle {
			for ptr in ([2]^Vec2_f64{&c.a,&c.b}) {
				k := [2]i64{i64(math.floor(ptr.x/OFFSET_JOIN_TOL)),i64(math.floor(ptr.y/OFFSET_JOIN_TOL))}
				found := false
				for x in -1 ..= 1 {
					for y in -1 ..= 1 {
						if pt,ok := points[k+{i64(x),i64(y)}]; ok && draw_len(ptr^-pt) < OFFSET_JOIN_TOL {
							ptr^,found = pt,true
							break
						}
					}
					if found { break }
				}
				if !found { points[k] = ptr^ }
			}
			if c.a == c.b && (c.kind == .Line || c.kind == .Arc && math.abs(c.v.x) < math.PI ||
			                    c.kind == .Cubic && draw_len(c.u-c.v) < OFFSET_JOIN_TOL) { continue }
		}
		path[n] = c
		n += 1
	}
	if closed {
		links,_ := draw_links(path[:n])
		for mate,k in links { if mate < 0 && path[k/2].kind != .Circle { return nil } }
	}
	return path[:n]
}

draw_parallel :: proc(src: []Draw_Curve,seed: int,d: f64,style := Draw_Join.Corner,raw := false) -> []Draw_Curve {
	if len(src) == 0 || math.abs(d) < OFFSET_JOIN_TOL { return nil }
	links,ok := draw_links(src)
	if !ok { return nil }
	closed,cleanup := true,false
	for mate,k in links { if mate < 0 && src[k/2].kind != .Circle { closed = false; break } }
	sign := make([]int,len(src),context.temp_allocator)
	// Propagate orientation in both directions from the picked segment.
	for n in 0 ..< len(src) {
		i := (seed+n)%len(src)
		if sign[i] != 0 { continue }
		sign[i] = 1
		for end in 0 ..< 2 {
			k := links[2*i+end]
			for k >= 0 && sign[k/2] == 0 {
				sign[k/2] = k%2 == end ? -1 : 1
				k = links[k~1]
			}
		}
	}
	out := make([dynamic]Draw_Curve,0,len(src),context.temp_allocator)
	start := make([]int,len(src)+1,context.temp_allocator)
	for c,i in src {
		start[i] = len(out)
		if !draw_offset_piece(c,d*f64(sign[i]),&out) {
			resize(&out,start[i])
			// An inside fillet can disappear before its neighboring runs do.
			if c.kind != .Arc || (!closed && !raw) { return nil }
			cleanup = true
		}
	}
	start[len(src)] = len(out)
	extra := make([dynamic]Draw_Curve,context.temp_allocator)
	for mate,k in links {
		if mate <= k { continue }
		i,j := k/2,mate/2
		if start[i] == start[i+1] || start[j] == start[j+1] { continue }
		x := k%2 == 0 ? start[i] : start[i+1]-1
		y := mate%2 == 0 ? start[j] : start[j+1]-1
		a,b := out[x],out[y]
		dist := d*f64(sign[i])
		corner := src[i].b
		if k%2 == 0 { a = draw_reverse(a); dist = -dist; corner = src[i].a }
		if mate%2 != 0 { b = draw_reverse(b) }
		if !draw_offset_join(&a,&b,corner,dist,&extra,style) { cleanup = true; continue }
		out[x] = k%2 == 0 ? draw_reverse(a) : a
		out[y] = mate%2 != 0 ? draw_reverse(b) : b
	}
	append(&out,..extra[:])
	if raw { return out[:] }
	splits := make([][dynamic]f64,len(out),context.temp_allocator)
	for &ts in splits { ts = make([dynamic]f64,context.temp_allocator) }
	result := out[:]
	if draw_offset_crosses(result,splits) || cleanup { result = draw_clean_parallel(src,result,d,splits) }
	return draw_weld_offset(result,closed)
}

Draw_Offset_Cache :: struct {
	network: bool,
	source,result: [dynamic]Draw_Curve,
	mouse: Vec2_f64,
	join: Draw_Join,
	distance_mm: f64,
}

// Avoid re-solving the same preview during UI animation and confirmation.
// The cache key includes selection order and transformed source geometry.
draw_transform :: proc(vs: ^Vector_Space_State,s: Draw_State,p: Vec2_f64,side: f64,preview := false) -> []Draw_Curve {
	if s.tool == .Offset {
		cache := &vs.offset_cache[side < 0 ? 1 : 0]
		if cache.source == nil {
			cache.source = make([dynamic]Draw_Curve,vs.allocator)
			cache.result = make([dynamic]Draw_Curve,vs.allocator)
		}
		changed := cache.mouse != p && !(cache.network && s.distance_mm > 0) ||
		           cache.join != s.join || cache.distance_mm != s.distance_mm
		n := 0
		for &it in vs.items {
			if !it.selected || it.kind != .Artwork || it.curve.group != 0 { continue }
			c := draw_from_item(&it)
			if n == len(cache.source) { append(&cache.source,c); changed = true }
			else if cache.source[n] != c { cache.source[n] = c; changed = true }
			n += 1
		}
		if changed || len(cache.source) != n {
			resize(&cache.source,n)
			cache.mouse,cache.join = p,s.join
			cache.distance_mm = s.distance_mm
			clear(&cache.result)
			cache.network = false
			append(&cache.result,..draw_offset_at(cache.source[:],p,side,s.join,s.distance_mm,&cache.network))
		}
		if preview { return cache.result[:] }
		out := make([]Draw_Curve,len(cache.result),context.temp_allocator)
		copy(out,cache.result[:])
		return out
	}
	origin,axis := p,Vec2_f64{0,1}
	if s.tool == .Mirror {
		if s.mode == 1 {
			origin,axis = s.p,p-s.p
			if s.count == 0 || draw_len(axis) < 1e-8 { return nil }
		} else if s.mode == 3 { axis = {1,0} }
	}
	source := make([dynamic]Draw_Curve,context.temp_allocator)
	for &it in vs.items {
		if it.kind == .Artwork && it.selected && it.curve.group == 0 { append(&source,draw_mirror(draw_from_item(&it),origin,axis)) }
	}
	return source[:]
}

// Both flanks and caps must be trimmed together. In particular a tight arc
// may lose its entire inner flank and leave the two end caps intersecting.
draw_stroke :: proc(src: []Draw_Curve,r: f64,style: Draw_Join) -> []Draw_Curve {
	raw := make([dynamic]Draw_Curve,context.temp_allocator)
	for d in ([2]f64{r,-r}) { append(&raw,..draw_parallel(src,0,d,style,true)) }
	for end in 0 ..< 2 {
		c := src[end*(len(src)-1)]
		p := draw_points(c)[end]
		n := draw_normal(c,f64(end))*r
		if end == 1 { n = -n }
		append(&raw,Draw_Curve{kind=.Arc,a=p+n,b=p-n,u=p,v={math.PI,0},selected=true,layer=c.layer,compound=c.compound,island=c.island})
	}
	splits := make([][dynamic]f64,len(raw),context.temp_allocator)
	for &ts in splits { ts = make([dynamic]f64,context.temp_allocator) }
	if draw_offset_crosses(raw[:],splits) {
		return draw_weld_offset(draw_clean_parallel(src,raw[:],r,splits),true)
	}
	return draw_weld_offset(raw[:],true)
}

// Ignore retraced input, including reversed spans. Endpoints alone cannot
// distinguish the two arcs of a lens or cubics with different handles.
draw_unique :: proc(src: []Draw_Curve) -> []Draw_Curve {
	seen := make(map[Draw_Curve]bool,len(src),context.temp_allocator)
	n := 0
	for c in src {
		r := c
		if r.a.x > r.b.x || r.a.x == r.b.x && r.a.y > r.b.y { r = draw_reverse(r) }
		if r.kind == .Circle { r.a,r.b,r.v = r.u,{draw_len(r.a-r.u),0},{2*math.PI,0} }
		key := Draw_Curve{kind=r.kind,a=r.a,b=r.b,u=r.u,v=r.v}
		if seen[key] { continue }
		seen[key] = true
		src[n] = c
		n += 1
	}
	return src[:n]
}

// Traverse from loose ends first so each run has a consistent tangent even
// when an importer reverses or shuffles individual edges.
draw_runs :: proc(source: []Draw_Curve) -> (closed,open: [dynamic][]Draw_Curve) {
	closed = make([dynamic][]Draw_Curve,context.temp_allocator)
	open = make([dynamic][]Draw_Curve,context.temp_allocator)
	links,_ := draw_links(source,pair_only=true)
	used := make([]bool,len(source),context.temp_allocator)
	buf := make([]Draw_Curve,len(source),context.temp_allocator)
	n := 0
	for pass in 0 ..< 2 {
		for mate,k in links {
			if used[k/2] || pass == 0 && mate >= 0 { continue }
			start := n
			j := k
			for j >= 0 && !used[j/2] {
				c := source[j/2]
				used[j/2] = true
				if j%2 != 0 { c = draw_reverse(c) }
				j = links[j~1]
				if n > start && c.kind == .Line && buf[n-1].kind == .Line && c.layer == buf[n-1].layer {
					u,v := buf[n-1].b-buf[n-1].a,c.b-c.a
					if draw_dot(u,v) > 0 && math.abs(draw_cross(u,v)) <= 1e-10*draw_len(u)*draw_len(v) {
						buf[n-1].b = c.b
						continue
					}
				}
				buf[n] = c
				n += 1
			}
			if j == k || source[k/2].kind == .Circle { append(&closed,buf[start:n]) }
			else { append(&open,buf[start:n]) }
		}
	}
	return
}

// A branched drawing describes strokes, not a collection of independent
// filled polygons. Sweep both sides in opposite directions. Inside corners
// return through the vertex so the overlap has positive winding everywhere.
Stroke_Edge :: struct { a,b: Vec2_f64 }

stroke_join :: proc(edges: ^[dynamic]Stroke_Edge,p,u,v: Vec2_f64,step: f64,style := Draw_Join.Round) {
	turn := draw_cross(u,v)
	if turn <= 0 && draw_dot(u,v) > 0 {
		if u != v { append(edges,Stroke_Edge{p+u,p},Stroke_Edge{p,p+v}) }
		return
	}
	angle := math.atan2(turn,draw_dot(u,v))
	if angle < -1e-10 && angle > -math.PI+1e-10 {
		append(edges,Stroke_Edge{p+u,p},Stroke_Edge{p,p+v})
		return
	}
	if angle < 0 { angle = math.PI }
	if style == .Bevel { append(edges,Stroke_Edge{p+u,p+v}); return }
	if style == .Corner && draw_dot(u,v) > -0.96875*draw_dot(u,u) {
		hit := p+(u+v)*(draw_dot(u,u)/(draw_dot(u,u)+draw_dot(u,v)))
		append(edges,Stroke_Edge{p+u,hit},Stroke_Edge{hit,p+v})
		return
	}
	n := max(1,int(math.ceil(angle/step)))
	// Rotate by a constant step and force the exact final endpoint.
	sine,cosine := math.sin(angle/f64(n)),math.cos(angle/f64(n))
	a := p+u
	for i in 1 ..= n {
		d := a-p
		b := i == n ? p+v : p+d*cosine+draw_perp(d)*sine
		append(edges,Stroke_Edge{a,b})
		a = b
	}
}

stroke_run :: proc(edges: ^[dynamic]Stroke_Edge,run: []Draw_Curve,r,tol,step: f64,closed: bool,pts: ^[dynamic]Vec2_f64,style: Draw_Join) {
	clip_flat(run,tol,pts)
	prev,first: Vec2_f64
	last := -1
	a := pts^[0]
	for b in pts^[1:] {
		d := b-a
		if draw_dot(d,d) < 1e-18 { continue }
		v := draw_perp(d)*(-r/draw_len(d))
		left,right := a+v,a-v
		if prev == {} { first = v }
		else if draw_dot(prev,v) >= r*r*math.cos(step) {
			// The tangent intersection differs from the circular join by
			// less than the chord tolerance. Skip its two radial edges.
			m := (prev+v)*(r*r/(r*r+draw_dot(prev,v)))
			left,right = a+m,a-m
			edges^[last].b,edges^[last+1].a = left,right
		} else {
			stroke_join(edges,a,prev,v,step,style)
			stroke_join(edges,a,-v,-prev,step,style)
		}
		last = len(edges^)
		append(edges,Stroke_Edge{left,b+v},Stroke_Edge{b-v,right})
		prev,a = v,b
	}
	if prev == {} { return }
	if closed {
		stroke_join(edges,a,prev,first,step,style)
		stroke_join(edges,a,-first,-prev,step,style)
	} else {
		stroke_join(edges,a,prev,-prev,step)
		stroke_join(edges,pts^[0],-first,first,step)
	}
}

// Fit against chord length. Check both vertices and the spans between
// them so a long straight section cannot acquire a bow between samples.
stroke_fit :: proc(pts: []Vec2_f64,dist: []f64,tol: f64,base: Draw_Curve,out: ^[dynamic]Draw_Curve) {
	n := len(pts)-1
	c := Draw_Curve{a=pts[0],b=pts[n],layer=base.layer,selected=true}
	if n == 1 { append(out,c); return }
	span := dist[n]-dist[0]
	split := n/2
	if n <= 32 && c.a != c.b {
		aa,ab,bb := f64(0),f64(0),f64(0)
		av,bv: Vec2_f64
		straight := true
		for i in 1 ..< n {
			t := (dist[i]-dist[0])/span
			s := 1-t
			a,b := 3*s*s*t,3*s*t*t
			v := pts[i]-c.a*s*s*s-c.b*t*t*t
			aa += a*a
			ab += a*b
			bb += b*b
			av += v*a
			bv += v*b
			d := pts[i]-draw_eval(c,t)
			if draw_dot(d,d) > tol*tol { straight = false }
		}
		if straight { append(out,c); return }
		// Accept circular runs only when both the sampled radii and the
		// chord interiors agree. Reject reversals and multi-turn fits.
		if n >= 4 {
			if center,ok := draw_three(c.a,pts[n/2],c.b); ok {
				radius := draw_len(c.a-center)
				sweep := f64(0)
				valid := true
				for i in 1 ..= n {
					u,v := pts[i-1]-center,pts[i]-center
					if math.abs(draw_len(v)-radius)>tol*0.1 || math.abs(draw_len((u+v)*0.5)-radius)>tol ||
					   draw_cross(u,v)*sweep < 0 { valid = false; break }
					sweep += math.atan2(draw_cross(u,v),draw_dot(u,v))
				}
				if valid && math.abs(sweep)>0.05 && math.abs(sweep)<2*math.PI {
					c.kind,c.u,c.v = .Arc,center,{sweep,0}
					append(out,c)
					return
				}
			}
		}
		det := aa*bb-ab*ab
		if det > 1e-10 {
			c.kind,c.u,c.v = .Cubic,(av*bb-bv*ab)/det,(bv*aa-av*ab)/det
			worst := f64(0)
			for i in 1 ..= n {
				for mid in 0 ..< 2 {
					t := (dist[i]-dist[0])/span
					p := pts[i]
					if mid == 1 { t -= (dist[i]-dist[i-1])/(2*span); p = (p+pts[i-1])*0.5 }
					d := draw_eval(c,t)-p
					if err := draw_dot(d,d); err > worst { worst,split = err,min(i,n-1) }
				}
			}
			if worst <= tol*tol { append(out,c); return }
		}
	}
	stroke_fit(pts[:split+1],dist[:split+1],tol,base,out)
	stroke_fit(pts[split:],dist[split:],tol,base,out)
}

stroke_simplify :: proc(input: []Draw_Curve,base: Draw_Curve,tol: f64) -> []Draw_Curve {
	// Exposed edges are already directed. A retraced stroke can contribute
	// the same edge twice, so index departures before following each ring.
	key :: proc(p: Vec2_f64) -> [2]i64 { return {i64(math.round(p.x*1e6)),i64(math.round(p.y*1e6))} }
	heads := make(map[[2]i64]int,len(input),context.temp_allocator)
	next := make([]int,len(input),context.temp_allocator)
	used := make([]bool,len(input),context.temp_allocator)
	for c,i in input {
		k := key(c.a)
		h := heads[k]
		for j := h; j != 0; j = next[j-1] {
			if key(input[j-1].b) == key(c.b) { used[i] = true; break }
		}
		if !used[i] { heads[k],next[i] = i+1,h }
	}
	pts := make([dynamic]Vec2_f64,context.temp_allocator)
	dist := make([dynamic]f64,context.temp_allocator)
	out := make([dynamic]Draw_Curve,0,len(input)/3,context.temp_allocator)
	for _,i in input {
		if used[i] { continue }
		clear(&pts)
		clear(&dist)
		append(&pts,input[i].a)
		append(&dist,0)
		k := i
		area := f64(0)
		for {
			c := input[k]
			used[k] = true
			end := key(c.b)
			closed := end == key(pts[0])
			if closed { c.b = pts[0] }
			area += draw_cross(c.a-pts[0],c.b-pts[0])
			append(&dist,dist[len(dist)-1]+draw_len(c.b-c.a))
			append(&pts,c.b)
			if closed { break }
			j := heads[end]
			for j != 0 && used[j-1] { j = next[j-1] }
			if j == 0 { return nil }
			k = j-1
			if next[k] != 0 {
				back := draw_angle(c.a-c.b)
				best := f64(7)
				for ; j != 0; j = next[j-1] {
					if used[j-1] { continue }
					turn := normalize_angle_2pi(back-draw_angle(input[j-1].b-c.b))
					if turn < best { k,best = j-1,turn }
				}
			}
		}
		// Remove tiny enclosed flecks by perimeter. An area cutoff would
		// also erase long, narrow slots between nearly parallel strokes.
		if area < 0 && dist[len(dist)-1] < 80*tol { continue }
		// A narrow cusp can run well past the last resolvable gap. Trim
		// both incident spans together until their separation reaches tol.
		for j in 1 ..< len(pts)-1 {
			p := pts[j]
			a,b := pts[j-1]-p,pts[j+1]-p
			if draw_dot(a,b) <= 0 { continue }
			l,h := draw_len(a),draw_len(b)
			if min(l,h) < 32*tol { continue }
			u,v := a/l,b/h
			if draw_dot(u,v) < 0.9992 { continue }
			d := min(l*0.9,h*0.9,tol/max(1e-8,draw_len(u-v)))
			pts[j] = p+(u+v)*(d*0.5)
		}
		for j in 1 ..< len(pts) { dist[j] = dist[j-1]+draw_len(pts[j]-pts[j-1]) }
		begin := len(out)
		stroke_fit(pts[:],dist[:],tol,base,&out)
		// Fitting a narrow loop can collapse both halves onto one line.
		// Restore its exact polygon instead of exporting a retraced cut.
		for c,j in out[begin:] {
			d := out[begin+(j+1)%(len(out)-begin)]
			if c.kind == .Line && d.kind == .Line && c.a == d.b {
				resize(&out,begin)
				for h in 1 ..< len(pts) {
					append(&out,Draw_Curve{a=pts[h-1],b=pts[h],layer=base.layer,selected=true})
				}
				break
			}
		}
	}
	return out[:]
}



draw_offset_at :: proc(source: []Draw_Curve,p: Vec2_f64,side: f64,style := Draw_Join.Round,distance_mm := f64(0),network: ^bool = nil,cancel: ^bool = nil,work: ^Clip_Work = nil,prepared: ^Clip_Prepared = nil,reference := false) -> []Draw_Curve {
	best := f64(1e30)
	for c in source {
		if distance_mm > 0 { best = distance_mm; break }
		box := draw_bounds(c)
		if p.x < box.min.x-best || p.x > box.max.x+best || p.y < box.min.y-best || p.y > box.max.y+best { continue }
		t := draw_near(c,p)
		d := p-draw_eval(c,t)
		best = min(best,draw_len(d))
	}
	if len(source) == 0 || best < OFFSET_JOIN_TOL { return nil }
	clean: []Draw_Curve
	if prepared!=nil { clean=prepared.clean[:] }
	if len(clean)==0 {
		tmp := make([]Draw_Curve,len(source),context.temp_allocator)
		// Retain a cut contour when a score duplicates its edge. Keep
		// file order within a layer for coincident source metadata.
		n := 0
		for layer in Proj_Layer {
			for c in source {
				if c.layer==layer { tmp[n]=c; n+=1 }
			}
		}
		clean = draw_unique(draw_weld_offset(tmp,false))
		clip_close_gaps(clean)
		if prepared!=nil { append(&prepared.clean,..clean) }
	}
	return clip_offset(clean,p,side,best,style,network,cancel,work,prepared,reference)
}

// Twice the signed area. The cubic correction integrates cross(B,B')
// in Bernstein form, relative to the first vertex for large translations.
draw_area2 :: proc(ring: []Draw_Curve) -> f64 {
	area := f64(0)
	for c in ring {
		area += draw_cross(c.a-ring[0].a,c.b-ring[0].a)
		switch c.kind {
		case .Line:
		case .Arc,.Circle:
			area += draw_dot(c.a-c.u,c.a-c.u)*(c.v.x-math.sin(c.v.x))
		case .Cubic:
			u,v,b := c.u-c.a,c.v-c.a,c.b-c.a
			area += 0.3*draw_cross(u,v)+0.3*draw_cross(u,b)+0.6*draw_cross(v,b)
		}
	}
	return area
}

// Split at intersections, then visit each directed edge once. Taking the
// first clockwise departure from the reverse tangent keeps one face on the left.
draw_faces :: proc(src: []Draw_Curve,cancel: ^bool = nil) -> [dynamic][]Draw_Curve {
	faces := make([dynamic][]Draw_Curve,context.temp_allocator)
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	splits := make([][dynamic]f64,len(src),context.temp_allocator)
	for &ts in splits { ts = make([dynamic]f64,context.temp_allocator) }
	_ = draw_offset_crosses(src,splits,true,cancel)
	for c,i in src {
		if clip_stop(cancel) { return faces }
		ts := splits[i]
		append(&ts,0,1)
		slice.sort(ts[:])
		for j in 1 ..< len(ts) {
			if ts[j]-ts[j-1] < 1e-9 { continue }
			r := path_interval(c,ts[j-1],ts[j])
			if !draw_valid(r) { continue }
			if r.kind == .Circle {
				if r.v.x < 0 { r = draw_reverse(r) }
				single := make([]Draw_Curve,1,context.temp_allocator)
				single[0] = r
				append(&faces,single)
				continue
			}
			append(&edges,r)
		}
	}
	path := draw_unique(draw_weld_offset(edges[:],false))
	links,_ := draw_links(path)
	// Peel dangling edges before tracing faces. Each incidence is removed
	// from its vertex ring at most once, even on a long chain.
	prev := make([]int,len(links),context.temp_allocator)
	for k,i in links { if k>=0 { prev[k]=i } }
	visited := make([]int,len(links),context.temp_allocator)
	for k,i in links {
		if k>=0 || visited[i]!=0 { continue }
		for j:=i; j>=0; {
			back := j~1
			visited[j],visited[back] = -1,-1
			next := links[back]
			if next<0 { break }
			if next==prev[back] {
				links[next] = -1
				j = next
			} else {
				links[prev[back]],prev[next] = next,prev[back]
				break
			}
		}
	}
	dirs := make([]Draw_Curve,len(links),context.temp_allocator)
	angles := make([]f64,len(links),context.temp_allocator)
	for &c,k in dirs {
		c = k%2 == 0 ? path[k/2] : draw_reverse(path[k/2])
		angles[k] = draw_angle(draw_normal(c,0))
	}
	walk := make([dynamic]int,context.temp_allocator)
	for _,start in dirs {
		if clip_stop(cancel) { return faces }
		if visited[start] != 0 { continue }
		clear(&walk)
		k := start
		for visited[k] == 0 {
			visited[k] = start+1
			append(&walk,k)
			back := k~1
			k = back
			best := f64(7)
			for j := links[back]; j >= 0 && j != back; j = links[j] {
				turn := normalize_angle_2pi(angles[back]-angles[j])
				if turn < best { best,k = turn,j }
			}
		}
		if k != start { continue }
		ring := make([dynamic]Draw_Curve,0,len(walk),context.temp_allocator)
		for j in walk {
			if visited[j~1] != start+1 { append(&ring,dirs[j]) }
		}
		if draw_area2(ring[:]) > 1e-10 { append(&faces,ring[:]) }
	}
	return faces
}

draw_profile_source :: proc(app: ^App_State) -> []Draw_Curve {
	vs := &app.vector_space
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	for piece in path_display(vs) { append(&src,piece.curve) }
	for it in vs.items {
		if it.kind != .Part { continue }
		view := it
		_,view.proj_id = flat_visible_projections(&view,app.diff.active,app.diff.mode)
		if view.proj_id != PROJ_ID_NONE { draw_contours(vs,&view,&src) }
	}
	return src[:]
}

draw_profile :: proc(src: []Draw_Curve,p: Vec2_f64,cancel: ^bool = nil) -> []Draw_Curve {
	// Empty vertical strips separate independent drawings. Discard everything
	// beyond the nearest gaps before computing any curve intersections.
	if len(src) == 0 { return nil }
	ranges := make([][2]f64,len(src),context.temp_allocator)
	left,right := p.x,p.x
	for c,i in src {
		l,h := min(c.a.x,c.b.x),max(c.a.x,c.b.x)
		if c.kind == .Cubic { l,h = min(l,c.u.x,c.v.x),max(h,c.u.x,c.v.x) }
		if c.kind == .Circle || c.kind == .Arc {
			r := draw_len(c.a-c.u)
			l,h = c.u.x-r,c.u.x+r
		}
		ranges[i] = {l,h}
		left,right = min(left,l),max(right,h)
	}
	coverage: [1024]int
	scale := f64(len(coverage)-1)/max(1e-6,right-left)
	for span in ranges {
		coverage[int((span.x-left)*scale)] += 1
		if j := int((span.y-left)*scale)+1; j < len(coverage) { coverage[j] -= 1 }
	}
	for i in 1 ..< len(coverage) { coverage[i] += coverage[i-1] }
	l := int((p.x-left)*scale)
	h := l
	for l > 0 && coverage[l] != 0 { l -= 1 }
	for h < len(coverage)-1 && coverage[h] != 0 { h += 1 }
	n := 0
	for span,i in ranges {
		if int((span.y-left)*scale) < l || int((span.x-left)*scale) > h { continue }
		src[n] = src[i]
		n += 1
	}
	clip_close_gaps(src[:n])
	faces := draw_faces(draw_unique(src[:n]),cancel)
	if clip_stop(cancel) { return nil }
	best,area := -1,f64(1e300)
	for ring,i in faces {
		if a := draw_area2(ring); a < area && path_inside(ring,p) { best,area = i,a }
	}
	if best < 0 { return nil }
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	append(&out,..faces[best])
	// Include immediate holes, excluding islands inside those holes.
	for hole,i in faces {
		a := draw_area2(hole)
		if a >= area { continue }
		q := draw_eval(hole[0],0.5)+draw_normal(hole[0],0.5)*OFFSET_JOIN_TOL
		if !path_inside(faces[best],q) { continue }
		nested := false
		for ring,j in faces {
			if j == i || j == best { continue }
			if b := draw_area2(ring); b > a && b < area && path_inside(ring,q) { nested = true; break }
		}
		if !nested { for c in hole { append(&out,draw_reverse(c)) } }
	}
	return out[:]
}

@(test)
test_lightburn_artwork :: proc(t: ^testing.T) {
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	if !app_execute_command(&app,Cmd_Load_Project{path="tests/golden/offset-objects.plyp"}) {
		testing.expect(t,false,"load offset reference")
		return
	}
	art := draw_collect(&app.vector_space)
	testing.expect_value(t,len(art),3202)
	if len(art) != 3202 { return }
	src,reference := art[:538],art[538:]

	start := timer_start()
	profile := draw_profile(draw_profile_source(&app),{174.37,15})
	fmt.printf("profile %d in %.3f ms\n",len(profile),timer_elapsed_ms(start))
	testing.expect(t,len(profile) > 0)
	start = timer_start()
	out := draw_offset_at(src,{},1,.Round,0.2)
	fmt.printf("offset %d in %.3f ms\n",len(out),timer_elapsed_ms(start))
	rings,loose := draw_runs(out)
	testing.expect_value(t,len(rings),65)
	testing.expect_value(t,len(loose),0)
	if len(out) == 0 { return }
	area := draw_area2(out)*0.5
	ref_area := -draw_area2(reference)*0.5
	fmt.printf("area %.4f reference %.4f\n",area,ref_area)
	testing.expect(t,math.abs(area-ref_area) < ref_area*0.002)
	// Register by bounding-box center only, retaining the original scale.
	bounds :: proc(curves: []Draw_Curve) -> Vec2_f64 {
		box: BBox2_f64
		init := false
		for c in curves {
			b := draw_bounds(c)
			bbox2_expand_point(&box,b.min,&init)
			bbox2_expand_point(&box,b.max,&init)
		}
		return (box.min+box.max)*0.5
	}
	delta := bounds(reference)-bounds(out)
	for pass in 0 ..< 2 {
		from,to,shift := out,reference,delta
		if pass == 1 { from,to,shift = reference,out,-delta }
		boxes := make([]BBox2_f64,len(to),context.temp_allocator)
		for c,i in to { boxes[i] = draw_bounds(c) }
		dist := make([dynamic]f64,context.temp_allocator)
		for c in from {
			for k in 0 ..< 3 {
				p := draw_eval(c,f64(k)/3)+shift
				best := f64(1)
				for b,i in boxes {
					if b.min.x > p.x+best || b.max.x < p.x-best || b.min.y > p.y+best || b.max.y < p.y-best { continue }
					best = min(best,draw_len(draw_eval(to[i],draw_near(to[i],p))-p))
				}
				append(&dist,best)
			}
		}
		slice.sort(dist[:])
		fmt.printf("boundary %d median %.5f p99 %.5f max %.5f mm\n",pass,dist[len(dist)/2],dist[len(dist)*99/100],dist[len(dist)-1])
		testing.expect(t,dist[len(dist)*99/100] < 0.016)
		testing.expect(t,dist[len(dist)-1] < 0.1)
	}

	// Exercise the same asynchronous handoff as a click before preview
	// completion. Only the settled command may push an undo snapshot.
	app.headless = false
	defer app.headless = true
	for tool in ([2]Draw_Tool{.Profile,.Offset}) {
		vs := &app.vector_space
		vector_space_clear_selection(vs)
		if tool == .Offset {
			for &it in vs.items { if it.kind == .Artwork && it.pos_mm.x < 210 { it.selected = true } }
		}
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=tool}))
		if tool == .Offset {
			testing.expect(t,draw_script(&app,[]string{"round"}))
			testing.expect(t,draw_script(&app,[]string{"distance","0.2"}))
		}
		start = timer_start()
		testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={174.37,15}}))
		testing.expect(t,app.draw.pending)
		worker_pool_wait_idle(&app.pool)
		draw_finish_solve(&app)
		_ = app_drain_commands(&app)
		fmt.printf("%v click through commit %.3f ms\n",tool,timer_elapsed_ms(start))
		testing.expect(t,!app.draw.pending && app.draw.changed)
		testing.expect_value(t,len(draw_collect(vs)),3202+(tool == .Offset ? len(out) : len(profile)))
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		testing.expect_value(t,len(draw_collect(vs)),3202)
	}
}

@(test)
test_outline_and_profile :: proc(t: ^testing.T) {
	arc := Draw_Curve{kind=.Arc,a={10,0},b={-10,0},v={math.PI,0}}
	for c in ([3]Draw_Curve{arc,{a={0,0},b={10,0}},{kind=.Cubic,a={0,0},u={0,60},v={70,60},b={70,0}}}) {
		chain := [1]Draw_Curve{c}
		out := draw_offset_at(chain[:],{5,3},1)
		testing.expect(t,len(out) >= 4)
		testing.expect(t,len(draw_offset_at(chain[:],{5,3},-1)) == 0)
		links,ok := draw_links(out)
		testing.expect(t,ok)
		for mate in links { testing.expect(t,mate >= 0) }
		if c.kind == .Arc { for edge in out { testing.expect(t,edge.kind == .Arc) } }
	}
	bow := [?]Draw_Curve{{a={0,0},b={20,20}},{a={20,20},b={0,20}},{a={0,20},b={20,0}},{a={20,0},b={0,0}}}
	testing.expect_value(t,len(draw_faces(bow[:])),2)
	loop := [?]Draw_Curve{{kind=.Cubic,a={0,0},u={20,20},v={-10,20},b={10,0}}}
	testing.expect_value(t,len(draw_faces(loop[:])),1)
	for style in Draw_Join {
		for chain in ([3][]Draw_Curve{bow[:3],bow[:2],bow[:1]}) {
			result := draw_offset_at(chain,{10,-1},1,style)
			testing.expect(t,len(result) > 0,"open crossing")
		}
	}
	for r in ([3]f64{9,10,11}) {
		chain := [1]Draw_Curve{arc}
		result := draw_stroke(chain[:],r,.Round)
		testing.expect(t,len(result) > 0,"collapsed inner arc")
	}
	branch := [?]Draw_Curve{{a={0,0},b={10,0}},{a={10,0},b={20,0}},{a={10,0},b={10,10}}}
	testing.expect(t,len(draw_offset_at(branch[:],{5,1},1)) > 0)
	for style in Draw_Join {
		for side in ([2]f64{1,-1}) {
			out := draw_offset_at(bow[:],{10,-1},side,style)
			testing.expect(t,len(out) > 0)
			links,ok := draw_links(out)
			testing.expect(t,ok)
			for mate in links { testing.expect(t,mate >= 0) }
		}
	}
	rings := [?]Draw_Curve{{kind=.Circle,a={10,0},b={10,0},v={2*math.PI,0}},{kind=.Circle,a={4,0},b={4,0},v={-2*math.PI,0}}}
	out := draw_offset_at(rings[:],{11,0},1)
	testing.expect_value(t,len(out),2)
	if len(out) == 2 {
		testing.expect_value(t,out[0].a.x,f64(11))
		testing.expect_value(t,out[1].a.x,f64(3))
	}
}

draw_points :: proc(c: Draw_Curve) -> [4]Vec2_f64 { return {c.a,c.b,c.u,c.v} }

draw_node_allowed :: proc(c: Draw_Curve,j,mode: int) -> bool {
	if c.group != 0 || c.warp_output || mode >= 4 { return false }
	if j < 2 { return mode != 3 && !(c.kind == .Circle && j == 1) }
	return mode != 2 && (c.kind == .Cubic || (j == 2 && c.kind != .Line))
}

// Auto picks points first. Segment and path filters expose only strokes.
// The low four bits of targets are explicit points. Bit 4 is a stroke.
// nodes is the derived transform mask, including shared ends of neighbours.
EDIT_STROKE :: u8(16)
EDIT_NAMES := [6]string{"","Auto","Anchors","Handles","Segments","Paths"}

draw_edit_hit :: proc(art: []Draw_Curve,p: Vec2_f64,zoom: f32,mode: int) -> (idx,node: int) {
	idx,node = -1,-1
	r := 8.0/f64(max(zoom,0.01))
	best := r*r
	if mode < 4 {
		for c,i in art {
			for pt,j in draw_points(c) {
				if !draw_node_allowed(c,j,mode) { continue }
				d := pt-p
				if ds := draw_dot(d,d); ds < best { idx,node,best = i,j,ds }
			}
		}
	}
	if idx >= 0 || mode == 2 || mode == 3 { return }
	for c,i in art {
		if c.group != 0 || c.warp_output { continue }
		b := draw_bounds(c)
		if p.x < b.min.x-r || p.x > b.max.x+r || p.y < b.min.y-r || p.y > b.max.y+r { continue }
		d := draw_eval(c,draw_near(c,p))-p
		if ds := draw_dot(d,d); ds < best { idx,best = i,ds }
	}
	return
}

draw_end_key :: proc(c: Draw_Curve,p: Vec2_f64) -> [4]i64 {
	return {i64(math.round(p.x*1e6)),i64(math.round(p.y*1e6)),i64(c.group),i64(c.island)}
}

draw_resolve_edit :: proc(art: []Draw_Curve,shared := true) {
	ends := make(map[[4]i64]bool,context.temp_allocator)
	for &c in art {
		if c.group != 0 || c.warp_output { c.targets = 0 }
		c.selected = c.targets & EDIT_STROKE != 0
		c.nodes = c.targets & 15
		if c.selected { c.nodes |= c.kind == .Circle ? 5 : 3 }
		if !shared || c.kind == .Circle { continue }
		if c.nodes & 1 != 0 { ends[draw_end_key(c,c.a)] = true }
		if c.nodes & 2 != 0 { ends[draw_end_key(c,c.b)] = true }
	}
	if len(ends) == 0 { return }
	for &c in art {
		if c.group != 0 || c.warp_output || c.kind == .Circle { continue }
		if ends[draw_end_key(c,c.a)] { c.nodes |= 1 }
		if ends[draw_end_key(c,c.b)] { c.nodes |= 2 }
	}
}

// New objects may coincide exactly with their originals until the first move.
// Only the newly selected strokes participate in that move.
draw_adopt_strokes :: proc(app: ^App_State) {
	if app.draw.tool != .Nodes { return }
	app.draw.mode = 1
	for &it in app.vector_space.items {
		if it.kind != .Artwork { continue }
		c := &it.curve
		c.targets,c.nodes = 0,0
		if it.selected && c.group == 0 && !c.warp_output {
			c.targets = EDIT_STROKE
			c.nodes = c.kind == .Circle ? 5 : 3
		}
	}
}

// Reuse connectivity through one box gesture. Command dispatch invalidates
// the cache on edits, including undo and tool changes.
draw_box_paths :: proc(app: ^App_State,art: []Draw_Curve,crossing: bool) -> []int {
	if app.draw.mode != 5 && (app.draw.mode != 1 || crossing) { return nil }
	cache := &app.vector_cache.artwork.edit_paths
	if len(cache^) != len(art) {
		if cap(cache^) == 0 { cache^ = make([dynamic]int,0,len(art),app.allocator) }
		resize(cache,len(art))
		copy(cache^[:],path_ids(art))
	}
	return cache^[:]
}

// Preview and commit use exactly the same selection arithmetic.
draw_edit_select :: proc(art: []Draw_Curve,mode: int,cmd: Cmd_Draw,i := -1,j := -1,roots: []int = nil) {
	hits := make([]u8,len(art),context.temp_allocator)
	paths := cmd.action == .Connected || mode == 5
	ids := roots
	auto_window := cmd.action == .Box && mode == 1 && !cmd.crossing
	if (auto_window || paths) && len(ids) != len(art) { ids = path_ids(art) }
	if cmd.action == .Box {
		box := BBox2_f64{cmd.p,cmd.drag}
		// A window over part of a path edits its points. Only promote
		// fully enclosed paths, so boxing two corners can still dissolve them.
		outside: []bool
		if auto_window {
			outside = make([]bool,len(art),context.temp_allocator)
			for c,k in art { if !bbox_inside_mm(draw_bounds(c),box) { outside[ids[k]] = true } }
		}
		for c,k in art {
			if c.group != 0 { continue }
			if auto_window {
				if !outside[ids[k]] { hits[k] = EDIT_STROKE; continue }
			} else if mode == 1 || mode >= 4 {
				if draw_box_hit(c,box,cmd.crossing) { hits[k] = EDIT_STROKE }
				continue
			}
			for pt,n in draw_points(c) {
				if !draw_node_allowed(c,n,mode) { continue }
				if pt.x >= box.min.x && pt.x <= box.max.x && pt.y >= box.min.y && pt.y <= box.max.y { hits[k] |= u8(1)<<uint(n) }
			}
		}
	} else if cmd.action == .All {
		for c,k in art {
			if c.group != 0 { continue }
			if mode == 1 || mode >= 4 { hits[k] = EDIT_STROKE; continue }
			for n in 0 ..< 4 { if draw_node_allowed(c,n,mode) { hits[k] |= u8(1)<<uint(n) } }
		}
	} else if i >= 0 {
		mask := EDIT_STROKE
		if !paths && j >= 0 { mask = u8(1)<<uint(j) }
		if cmd.mode == 1 && (art[i].targets & mask != 0 || j >= 0 && art[i].nodes & mask != 0) { return }
		hits[i] = mask
		if mask < 4 && art[i].kind != .Circle {
			key := draw_end_key(art[i],draw_points(art[i])[j])
			for c,k in art {
				if c.kind == .Circle || c.group != 0 { continue }
				if draw_end_key(c,c.a) == key { hits[k] |= 1 }
				if draw_end_key(c,c.b) == key { hits[k] |= 2 }
			}
		}
	}
	if paths {
		include := make([]bool,len(art),context.temp_allocator)
		window := cmd.action == .Box && !cmd.crossing
		for id,k in ids { if (hits[k] != 0) != window { include[id] = true } }
		for id,k in ids { hits[k] = include[id] != window ? EDIT_STROKE : 0 }
	}
	for &c,k in art {
		if hits[k] == EDIT_STROKE {
			// A stroke supersedes its explicit control points.
			c.targets &= EDIT_STROKE
		} else if cmd.subtract && c.selected && hits[k] & c.nodes != 0 {
			c.targets = c.nodes
		}
		if cmd.additive && cmd.subtract { c.targets ~= hits[k] }
		else if cmd.subtract { c.targets &~= hits[k] }
		else if cmd.additive { c.targets |= hits[k] }
		else { c.targets = hits[k] }
	}
	// Whole paths and replacement windows already cover their shared ends.
	draw_resolve_edit(art,cmd.additive || cmd.subtract || !(paths || auto_window || cmd.action == .All))
}

draw_node_bounds :: proc(vs: ^Vector_Space_State,preview := Cmd_Draw{},slots: []int = nil,gesture: ^[2]int = nil,grab: ^Vec2_f64 = nil) -> (count: int,b: BBox2_f64,ok: bool) {
	when ODIN_TEST { if slots == nil { local_work.scans += 1 } }
	if warp_has_selected(&vs.warp) {
		for i in 0 ..< warp_count(&vs.warp.mesh) {
			if !vs.warp.selected[i] { continue }
			bbox2_expand_point(&b,warp_control(&vs.warp,i,preview),&ok)
			count += 1
		}
		return
	}
	best := f64(1e30)
	start := grab != nil ? grab^ : Vec2_f64{}
	for k in 0 ..< (slots != nil ? len(slots) : len(vs.items)) {
		it := &vs.items[slots != nil ? slots[k] : k]
		if it.kind != .Artwork || it.curve.nodes == 0 { continue }
		if gesture != nil {
			if gesture.x == 0 { gesture.y = int(it.id) }
			gesture.x += 1
		}
		c := path_preview(draw_from_item(it),preview)
		for p,i in draw_points(c) {
			if c.nodes & (u8(1)<<uint(i)) == 0 { continue }
			bbox2_expand_point(&b,p,&ok)
			count += 1
			if grab != nil {
				if d := draw_len(p-start); d < best { best,grab^ = d,p }
			}
		}
	}
	return
}

draw_transform_point :: proc(p: Vec2_f64,cmd: Cmd_Draw) -> Vec2_f64 {
	if cmd.align != .None { return p+align_delta(cmd.align,{cmd.p,cmd.drag},{p,p}) }
	r := cmd.p+rotate_vec2_cw_deg(p-cmd.p,cmd.angle)*cmd.scale+cmd.drag
	if cmd.axis == .X { r.y = p.y }
	if cmd.axis == .Y { r.x = p.x }
	return r
}

draw_edit_curve :: proc(c: Draw_Curve,cmd: Cmd_Draw,invalid: ^bool = nil) -> Draw_Curve {
	if cmd.action != .Transform || c.nodes == 0 { return c }
	valid := false
	defer { if !valid && invalid != nil { invalid^ = true } }
	r := c
	for ptr,j in ([4]^Vec2_f64{&r.a,&r.b,&r.u,&r.v}) {
		follow := c.kind == .Cubic && j >= 2 && c.nodes & (u8(1)<<uint(j-2)) != 0 && cmd.align == .None
		if c.nodes & (u8(1)<<uint(j)) == 0 && !follow { continue }
		ptr^ = draw_transform_point(ptr^,cmd)
	}
	switch c.kind {
	case .Line:
	case .Cubic:
		if cmd.align != .None {
			if c.nodes & 4 == 0 { r.u += r.a-c.a }
			if c.nodes & 8 == 0 { r.v += r.b-c.b }
		}
	case .Circle,.Arc:
		if c.nodes & 4 != 0 {
			if c.nodes & 1 == 0 { r.a += r.u-c.u }
			if c.nodes & 2 == 0 { r.b += r.u-c.u }
		}
		if c.kind == .Circle { r.b = r.a }
		else if c.nodes & 3 == 3 {
			old,new := c.b-c.a,r.b-r.a
			if draw_len(old) < 1e-9 { return c }
			r.u = r.a+rotate_vec2_cw_deg(c.u-c.a,(draw_angle(new)-draw_angle(old))*180/math.PI)*(draw_len(new)/draw_len(old))
		} else if c.nodes & 3 != 0 {
			center,ok := draw_three(r.a,draw_eval(c,0.5),r.b)
			if !ok { return c }
			r.u = center
			r.v.x = normalize_angle_2pi(draw_angle(r.b-center)-draw_angle(r.a-center))
			if c.v.x < 0 { r.v.x -= 2*math.PI }
		}
	}
	valid = draw_valid(r)
	return valid ? r : c
}

draw_box_hit :: proc(c: Draw_Curve,box: BBox2_f64,crossing: bool) -> bool {
	b := draw_bounds(c)
	if bbox_inside_mm(b,box) { return true }
	if !crossing || b.min.x > box.max.x || b.min.y > box.max.y || b.max.x < box.min.x || b.max.y < box.min.y { return false }
	if c.kind == .Line { return segment_intersects_rect(c.a,c.b,box) }
	q := [4]Vec2_f64{box.min,{box.max.x,box.min.y},box.max,{box.min.x,box.max.y}}
	ts := make([dynamic]f64,context.temp_allocator)
	for pt,i in q {
		draw_roots(c,{a=pt,b=q[(i+1)%4]},0,1,&ts)
		if len(ts) > 0 { return true }
	}
	return false
}

// Walk through a run of deleted anchors from each surviving end. Segment
// storage order and orientation are independent of traversal order.
draw_delete_nodes :: proc(app: ^App_State,art: []Draw_Curve) -> bool {
	vs := &app.vector_space
	links,_ := draw_links(art)
	cut := make([]bool,len(links),context.temp_allocator)
	remove := make([]bool,len(art),context.temp_allocator)
	changed := false
	for &c,i in art {
		if c.group != 0 || c.nodes == 0 { continue }
		changed = true
		if c.kind == .Circle { remove[i] = true; continue }
		if c.kind == .Cubic {
			if c.nodes & 4 != 0 { c.u = c.a }
			if c.nodes & 8 != 0 { c.v = c.b }
			if c.u == c.a && c.v == c.b && c.nodes & 3 == 0 { c.kind,c.u,c.v = .Line,{},{} }
		} else if c.kind == .Arc && c.nodes & 4 != 0 && c.nodes & 3 == 0 {
			c.kind,c.u,c.v = .Line,{},{}
		}
		for end in 0 ..< 2 {
			if c.nodes & (u8(1)<<uint(end)) == 0 { continue }
			k := 2*i+end
			mate := links[k]
			if mate >= 0 {
				if links[mate] != k {
					app_set_status(app,"Separate the branches before deleting this junction")
					return false
				}
				cut[mate] = true
			}
			cut[k] = true
		}
		c.nodes = 0
	}
	if !changed { app_set_status(app,"Select points to delete"); return false }
	for i in 0 ..< len(art) {
		if cut[2*i] || cut[2*i+1] { remove[i] = true }
	}
	for deleted,k in cut {
		if deleted || !cut[k~1] { continue }
		to := links[k~1]
		for to >= 0 && cut[to~1] { to = links[to~1] }
		if to < 0 { continue }
		end := to~1
		if end <= k { continue }
		a,b := art[k/2],art[end/2]
		if k%2 == 1 { a = draw_reverse(a) }
		if end%2 == 0 { b = draw_reverse(b) }
		if draw_len(a.a-b.b) < 1e-8 { continue }
		bridge := a
		bridge.kind,bridge.b,bridge.u,bridge.v = .Line,b.b,{},{}
		if a.kind == .Cubic || b.kind == .Cubic {
			bridge.kind = .Cubic
			bridge.u = a.kind == .Cubic ? a.u : a.a
			bridge.v = b.kind == .Cubic ? b.v : b.b
		} else if a.kind == .Arc && b.kind == .Arc && draw_len(a.u-b.u) < 1e-7 && a.v.x*b.v.x > 0 &&
		          draw_len(a.b-b.a) < 1e-7 {
			bridge.kind,bridge.u,bridge.v.x = .Arc,a.u,a.v.x+b.v.x
		}
		// With only two anchors left a straight return edge would be coincident.
		if bridge.kind == .Line && links[k] >= 0 {
			back := links[k]
			if back~1 == links[end] && art[back/2].kind == .Line { continue }
			if back < k && cut[back~1] && !remove[back/2] && art[back/2].kind == .Line {
				prev := art[back/2]
				if draw_len(prev.a-bridge.a) < 1e-7 && draw_len(prev.b-bridge.b) < 1e-7 { continue }
			}
		}
		art[k/2],remove[k/2] = bridge,false
	}
	n,j,kept := 0,0,0
	for it in vs.items {
		if it.kind == .Artwork {
			j += 1
			if remove[j-1] {
				if it.id == vs.selected_item { vs.selected_item = FLAT_ITEM_NONE }
				continue
			}
			art[kept] = art[j-1]
			kept += 1
		}
		vs.items[n] = it
		n += 1
	}
	resize(&vs.items,n)
	draw_commit(vs,art[:kept])
	vector_space_recompute_ids(vs)
	return true
}

// This storage outlives project switches. The worker never borrows the
// editable item array, and the UI reads output only after the pool's acquire.
Draw_Solve :: struct {
	cancel: bool,
	tool: Draw_Tool,
	join: Draw_Join,
	both,network: bool,
	mouse: Vec2_f64,
	distance: f64,
	source,result,other: [dynamic]Draw_Curve,
	preview,preview_other: [dynamic]Draw_Curve,
	second: []Draw_Curve,
	work: Clip_Work,
	prepared: Clip_Prepared,
}

draw_solve_worker :: proc(data: rawptr) {
	job := cast(^Draw_Solve)data
	parallel := job.both && lane_count()>1
	work: ^Clip_Work
	if job.tool==.Offset && !parallel && lane_count()>1 {
		work = &job.work
		if lane_idx()!=0 {
			for {
				lane_sync()
				if work.phase==.Done { return }
				clip_work(work)
				lane_sync()
			}
		}
	}
	defer {
		if work!=nil {
			work^ = {}
			lane_sync()
		}
	}
	if lane_idx() != 0 {
		if parallel {
			if lane_idx()==1 {
				job.second = draw_offset_at(job.source[:],job.mouse,-1,job.join,job.distance,nil,&job.cancel)
			}
			lane_sync()
			lane_sync()
		}
		return
	}
	clear(&job.result)
	clear(&job.other)
	job.network = false
	if job.tool == .Profile {
		src := make([]Draw_Curve,len(job.source),context.temp_allocator)
		copy(src,job.source[:])
		append(&job.result,..draw_profile(src,job.mouse,&job.cancel))
	} else {
		append(&job.result,..draw_offset_at(job.source[:],job.mouse,1,job.join,job.distance,&job.network,&job.cancel,work,&job.prepared))
		if parallel {
			lane_sync()
			if !job.network && !clip_stop(&job.cancel) { append(&job.other,..job.second) }
			job.second = nil
			lane_sync()
		} else if job.both && !job.network {
			append(&job.other,..draw_offset_at(job.source[:],job.mouse,-1,job.join,job.distance,nil,&job.cancel))
		}
	}
}

draw_solve :: proc(app: ^App_State,p: Vec2_f64,src: []Draw_Curve,commit := false) -> (out,other: []Draw_Curve,ready: bool) {
	s,job := &app.draw,&app.vector_cache.artwork.solve
	both := s.tool == .Offset && s.mode == 2
	same := job.tool == s.tool && len(job.source)==len(src)
	if same {
		for c,i in src { if c != job.source[i] { same = false; break } }
	}
	if worker_pool_active_job(&app.pool) != .None {
		if app.pool.job.user_data == job && (!same || job.both != both || job.join != s.join ||
		   commit && (job.distance != s.distance_mm || job.mouse != p)) {
			intrinsics.atomic_store_explicit(&job.cancel,true,.Relaxed)
		}
		if same { return job.preview[:],job.preview_other[:],false }
		return
	}
	if same && !job.cancel {
		if job.both == both && job.join == s.join && job.distance == s.distance_mm &&
		   (job.mouse == p || job.prepared.fixed_side && job.distance > 0) { return job.result[:],job.other[:],true }
		job.preview,job.result = job.result,job.preview
		job.preview_other,job.other = job.other,job.preview_other
	} else if !same {
		clear(&job.prepared.clean)
		clear(&job.prepared.ordered)
		job.prepared.tol,job.prepared.fixed_side = 0,false
		clear(&job.preview)
		clear(&job.preview_other)
	}
	if job.source.allocator.procedure == nil {
		job.source = make([dynamic]Draw_Curve,app.allocator)
		job.prepared.clean.allocator,job.prepared.region.allocator = app.allocator,app.allocator
		job.prepared.ordered.allocator = app.allocator
		job.prepared.paths.allocator,job.prepared.ends.allocator = app.allocator,app.allocator
		job.prepared.loops.allocator,job.prepared.chains.allocator = app.allocator,app.allocator
		job.result = make([dynamic]Draw_Curve,app.allocator)
		job.other = make([dynamic]Draw_Curve,app.allocator)
		job.preview = make([dynamic]Draw_Curve,app.allocator)
		job.preview_other = make([dynamic]Draw_Curve,app.allocator)
	}
	if !same {
		clear(&job.source)
		append(&job.source,..src)
	}
	job.cancel = false
	job.tool,job.mouse,job.both,job.join,job.distance = s.tool,p,both,s.join,s.distance_mm
	if !worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=draw_solve_worker,user_data=job}) {
		job.tool = .Off
	}
	return job.preview[:],job.preview_other[:],false
}

draw_selected_source :: proc(vs: ^Vector_Space_State) -> []Draw_Curve {
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	for &it in vs.items {
		if it.kind == .Artwork && it.selected && it.curve.group == 0 { append(&src,draw_from_item(&it)) }
	}
	return src[:]
}

// A filter has nothing to resolve when no source or control is selected.
// Linked parts and mixed curves do not change that fact.
draw_reuse_selection :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	c := &app.vector_cache.artwork
	#partial switch cmd.action {
	case .Mode: if app.draw.tool != .Nodes { return false }
	case .Tool: if cmd.tool != .Nodes && cmd.tool != .Off { return false }
	case: return false
	}
	return !c.selected && !c.has_targets && !c.other_selected && !c.dragging && !c.refresh_selection &&
	       app.vector_space.warp.owner == 0 && !app.diff.active && draw_retained_valid(c,&app.vector_space)
}

draw_auto_select :: proc(app: ^App_State, filter: Auto_Select) {
	vs := &app.vector_space
	scoped := false
	for &it in vs.items {
		if it.selected || it.kind == .Artwork && it.curve.targets != 0 {
			scoped = true
			break
		}
	}
	// Keep an explicit point selection intact when filtering it by Nodes or Everything.
	if scoped && filter == .Everything {
		app_set_status(app,"Auto select  /  Kept current selection")
		return
	}
	nodes := filter == .Nodes
	vs.selected_item = FLAT_ITEM_NONE
	count := 0
	for &it,i in vs.items {
		art := it.kind == .Artwork && it.curve.group == 0
		eligible := (!scoped || it.selected) && !(app.draw.parts_only && it.kind == .Artwork)
		selected := false
		targets,mask := u8(0),u8(0)
		if nodes && art && !it.curve.warp_output {
			if !eligible {
				targets,mask = it.curve.targets,it.curve.nodes
				selected = it.selected
			} else {
				targets = it.curve.kind == .Circle ? 1 : 3
				mask = targets
			}
		} else if eligible {
			switch filter {
			case .Components: selected = it.kind == .Part
			case .Sheets: selected = it.kind == .Sheet
			case .Text: selected = it.kind == .Label
			case .Everything: selected = it.kind != .Group && (it.kind != .Artwork || art)
			case .Nodes:
			}
		}
		if it.selected != selected || it.curve.targets != targets || it.curve.nodes != mask {
			vector_note_selection(vs,i)
			it.selected,it.curve.targets,it.curve.nodes = selected,targets,mask
		}
		if selected { vs.selected_item = it.id }
		if selected || targets != 0 { count += 1 }
	}
	s := &app.draw
	s^ = {layer=s.layer,join=s.join,tool=nodes ? .Nodes : .Off,mode=nodes ? 2 : 1,parts_only=s.parts_only}
	app_set_status(app,"Auto select %v  /  %d items",filter,count)
}

draw_clear_artwork_selection :: proc(vs: ^Vector_Space_State) {
	for &it,i in vs.items {
		if it.kind != .Artwork || !it.selected && it.curve.targets == 0 && it.curve.nodes == 0 { continue }
		vector_note_selection(vs,i)
		it.selected,it.curve.targets,it.curve.nodes = false,0,0
		if vs.selected_item == it.id { vs.selected_item = FLAT_ITEM_NONE }
	}
}

// The committed index remains valid while a preview or a newer projection
// is in flight. A changed document or an untracked selection invalidates it.
draw_local_nodes :: proc(app: ^App_State) -> bool {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	return !c.dragging && !c.other_selected && app.rebuild == nil &&
	       (!c.refresh_selection || c.point_epoch != 0 && c.point_epoch == app.rebuild_epoch) &&
	       vs.warp_group_count == 0 && vs.warp.owner == 0 && !app.diff.active &&
	       draw_retained_valid(c,vs)
}

draw_node_slots :: proc(app: ^App_State) -> []int {
	c := &app.vector_cache.artwork
	if draw_local_nodes(app) && c.has_targets { return c.node_slots[:] }
	return nil
}

draw_unique_slots :: proc(slots: []int) -> []int {
	slice.sort(slots)
	n := 0
	for slot in slots {
		if n == 0 || slots[n-1] != slot { slots[n] = slot; n += 1 }
	}
	return slots[:n]
}

draw_query_sources :: proc(c: ^Draw_Retained,box: BBox2_f64,sample: ^Profile_Sample = nil) -> []int {
	start := timer_start()
	slots := make([dynamic]int,context.temp_allocator)
	draw_extent_query(c.extents[:],box,nil,&slots)
	draw_extent_query(c.controls[:],box,nil,&slots)
	unique := draw_unique_slots(slots[:])
	if sample != nil {
		sample.spatial += timer_elapsed_ms(start)
		sample.candidates += len(unique)
	}
	return unique
}

draw_note_highlight :: proc(c: ^Draw_Retained,i: int) {
	k := draw_stroke_index(c,i)
	if k < len(c.stroke_slots) && c.stroke_slots[k] == i {
		append(&c.highlights,k)
		vector_include_slot(&c.point_range,k)
	}
}
// Walk only endpoint neighbours of the picked component. Compound IDs
// can connect disjoint contours, so defer those to the full path resolver.
draw_query_path :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained,slots: ^[dynamic]int) -> bool {
	seen := make(map[[4]i64]bool,context.temp_allocator)
	near := make([dynamic]int,context.temp_allocator)
	for i := 0; i < len(slots^); i += 1 {
		curve := draw_from_item(&vs.items[slots^[i]])
		if curve.compound != 0 { return false }
		if curve.kind == .Circle { continue }
		for p in ([2]Vec2_f64{curve.a,curve.b}) {
			key := draw_end_key(curve,p)
			if seen[key] { continue }
			seen[key] = true
			e := Vec2_f64{0.000002,0.000002}
			clear(&near)
			draw_extent_query(c.extents[:],{p-e,p+e},nil,&near)
			for slot in near {
				other := draw_from_item(&vs.items[slot])
				if other.kind != .Circle && (draw_end_key(other,other.a) == key || draw_end_key(other,other.b) == key) {
					append(slots,slot)
				}
			}
		}
	}
	return true
}

// Resolve the hit in document order, then add the old selection and
// neighbours outside the pick radius before applying the edit rules.
draw_local_selection :: proc(app: ^App_State,cmd: Cmd_Draw,miss: ^bool = nil) -> bool {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	enter := cmd.action == .Tool && cmd.tool == .Nodes
	leave := cmd.action == .Tool && cmd.tool == .Off
	if !draw_local_nodes(app) { return false }
	if enter {
		if !c.selected || c.has_targets { return false }
	} else if app.draw.tool != .Nodes { return false }
	slots := make([dynamic]int,context.temp_allocator)
	if leave && c.selected {
		for slot in c.node_slots { if vs.items[slot].selected { append(&slots,slot) } }
		if !draw_query_path(vs,c,&slots) { return false }
	}
	if cmd.action == .Point {
		r := 8.0/f64(max(vs.zoom,0.01))+0.000002
		hits := draw_query_sources(c,{cmd.p-{r,r},cmd.p+{r,r}},&app.profiler.sample)
		curves := make([]Draw_Curve,len(hits),context.temp_allocator)
		for slot,k in hits { curves[k] = draw_from_item(&vs.items[slot]) }
		i,j := draw_edit_hit(curves,cmd.p,vs.zoom,app.draw.mode)
		if i >= 0 { app.profiler.sample.source = int(vs.items[hits[i]].id) }
		if i < 0 && cmd.mode == 1 { miss^ = true; return true }
		if i >= 0 && app.draw.mode == 5 {
			append(&slots,hits[i])
			if !draw_query_path(vs,c,&slots) { return false }
		} else if i >= 0 && j < 0 && curves[i].kind != .Circle {
			for p in ([2]Vec2_f64{curves[i].a,curves[i].b}) {
				e := Vec2_f64{0.000002,0.000002}
				draw_extent_query(c.extents[:],{p-e,p+e},nil,&slots)
			}
		}
		append(&slots,..hits)
	}
	for k in c.node_slots {
		it := &vs.items[k]
		if it.kind != .Artwork || !it.selected && it.curve.nodes == 0 && it.curve.targets == 0 { continue }
		append(&slots,k)
		// A previous move may have landed on another endpoint since the
		// last selection. Modifier clicks resolve these neighbours too.
		if !leave && (cmd.action != .Point || cmd.additive || cmd.subtract) && it.curve.kind != .Circle {
			curve := draw_from_item(it)
			for p,j in ([2]Vec2_f64{curve.a,curve.b}) {
				if !it.selected && curve.targets & (u8(1)<<uint(j)) == 0 { continue }
				e := Vec2_f64{0.000002,0.000002}
				draw_extent_query(c.extents[:],{p-e,p+e},nil,&slots)
			}
		}
	}
	unique := draw_unique_slots(slots[:])
	art := make([]Draw_Curve,len(unique),context.temp_allocator)
	for slot,k in unique { art[k] = draw_from_item(&vs.items[slot]) }
	if enter {
		for &curve in art { if curve.selected { curve.targets = EDIT_STROKE } }
		draw_resolve_edit(art)
	} else if leave {
		for &curve in art { curve.nodes,curve.targets = 0,0 }
		if c.selected { path_expand(art) }
	} else if cmd.action == .Mode {
		if cmd.mode != app.draw.mode { draw_filter_nodes(art,cmd.mode) }
	} else {
		i,j := draw_edit_hit(art,cmd.p,vs.zoom,app.draw.mode)
		draw_edit_select(art,app.draw.mode,cmd,i,j)
	}
	clear(&c.node_slots)
	c.selected = false
	vs.selected_item = FLAT_ITEM_NONE
	for curve,k in art {
		slot := unique[k]
		it := &vs.items[slot]
		if curve.selected {
			if !c.selected { c.layer = curve.layer }
			c.selected,vs.selected_item = true,it.id
		}
		if curve.selected || curve.nodes != 0 || curve.targets != 0 { append(&c.node_slots,slot) }
		if it.curve.nodes == curve.nodes && it.curve.targets == curve.targets && it.selected == curve.selected { continue }
		vector_note_selection(vs,slot)
		draw_note_highlight(c,slot)
		it.curve.nodes,it.curve.targets,it.selected = curve.nodes,curve.targets,curve.selected
	}
	c.has_targets = !leave && len(c.node_slots) > 0
	app.draw.pressed,app.draw.pending = false,false
	// Dispatch advances the epoch once. Another command before paint must
	// invalidate this hint, including a second selection on the same revision.
	c.point_epoch = app.rebuild_epoch+1
	return true
}

draw_filter_nodes :: proc(art: []Draw_Curve,mode: int) {
	for &c in art {
		if mode == 2 { c.targets = c.nodes & 3 }
		if mode == 3 { c.targets = c.nodes & 12 }
		if mode >= 4 { c.targets &= EDIT_STROKE }
	}
	draw_resolve_edit(art)
}

draw_execute :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	vs,s := &app.vector_space,&app.draw
	s.changed = false
	if cmd.action == .Tool { app.offset_edit = {} }
	if s.parts_only && (cmd.action == .Auto_Select && cmd.filter == .Nodes ||
	                    cmd.action == .Select && cmd.index >= 0 || cmd.action == .Connected ||
	                    cmd.action == .Frame_Source || cmd.action == .All || cmd.action == .Box) { return false }
	if cmd.action == .Offset_Distance {
		if cmd.p.x < 0 || math.is_inf(cmd.p.x) || math.is_nan(cmd.p.x) { return false }
		s.distance_mm = cmd.p.x
		return true
	}
	if cmd.action == .Tool && vs.warp.owner != 0 {
		if cmd.tool == .Nodes { vs.warp.selected = {} }
		else { app.inspector_edit.field = .None; vs.warp = {} }
	}
	if cmd.action == .Tool && cmd.parts_only {
		if !draw_reuse_selection(app,cmd) { draw_clear_artwork_selection(vs) }
		s^ = {layer=s.layer,join=s.join,mode=1,parts_only=true}
		app_set_status(app,"Arrange  /  Part")
		return true
	}
	if s.tool == .Nodes && vs.warp_group_count != 0 {
		#partial switch cmd.action {
		case .Point:
			if vs.warp.owner != 0 && warp_hit(&vs.warp,cmd.p,vs.zoom) >= 0 { return warp_draw_command(app,cmd) }
			if warp_pick_lattice(app,cmd) { return true }
			if vs.warp.owner != 0 && cmd.mode == 0 { vs.warp = {} }
		case .Connected:
			if cmd.index < 0 {
				if vs.warp.owner != 0 && warp_select_edge(&vs.warp,cmd,vs.zoom) { return true }
				if warp_pick_lattice(app,cmd) { return true }
				if vs.warp.owner != 0 { vs.warp = {} }
			}
		case .Box:
			if vs.warp.owner != 0 && (cmd.additive || cmd.subtract || warp_box_hits_edit(&vs.warp,{cmd.p,cmd.drag})) {
				return warp_draw_command(app,cmd)
			}
			if vs.warp.owner != 0 { vs.warp = {} }
			else {
				ordinary_hit := false
				box := BBox2_f64{cmd.p,cmd.drag}
				for &it in vs.items {
					if it.kind != .Artwork || it.curve.group != 0 || it.curve.warp_output { continue }
					if draw_box_hit(draw_from_item(&it),box,cmd.crossing) { ordinary_hit = true; break }
				}
				if !ordinary_hit && warp_pick_box(app,cmd) { return true }
			}
		case .All:
			if vs.warp.owner != 0 { return warp_draw_command(app,cmd) }
		case .Transform:
			if warp_has_selected(&vs.warp) { return warp_draw_command(app,cmd) }
			if vs.warp.owner != 0 { vs.warp = {} }
		case .Select:
			if vs.warp.owner != 0 {
				if cmd.index < 0 { vs.warp.selected = {} }
				else { vs.warp = {} }
			}
		case .Mode:
		case:
			if vs.warp.owner != 0 { vs.warp = {} }
		}
	}
	if s.tool == .Off && (cmd.action == .Combine || cmd.action == .Bind || cmd.action == .Transform && cmd.axis != .None) {
		if idx := warp_selected(vs); idx >= 0 {
			m: Warp_Mesh
			if warp_read(vs,&vs.items[idx],&m) && m.suspended == 0 {
				app_set_status(app,"Double-click to edit source or Apply Warp before changing individual curves")
				return false
			}
		}
	}
	if cmd.action == .Tool && cmd.tool == .Nodes && vs.warp.owner == 0 && warp_enter(app,warp_edit_target(vs)) { return true }
	if cmd.action == .Auto_Select {
		draw_auto_select(app,cmd.filter)
		return true
	}
	if cmd.action == .Frame_Source {
		if !draw_execute(app,{action=.Select,index=cmd.index}) { return false }
		return app_execute_command_inner(app,Cmd_Frame_Selection{arrange=true})
	}
	// A standalone circle has no endpoint adjacency or compound siblings.
	// Selecting it does not need a connectivity map for the whole drawing.
	if cmd.action == .Select && cmd.index >= 0 && s.tool == .Off {
		n := 0
		for &it,i in vs.items {
			if it.kind != .Artwork { continue }
			if n == cmd.index {
				if parent := warp_parent(vs,&it); parent >= 0 {
					select_group := !cmd.additive || !it.selected
					if !cmd.additive { vector_space_clear_selection(vs) }
					warp_select_children(vs,vs.items[parent].id,select_group)
					return true
				}
				if it.curve.kind != .Circle || it.curve.compound != 0 { break }
				if !cmd.additive { vector_space_clear_selection(vs) }
				vector_note_selection(vs,i)
				it.selected = !cmd.additive || !it.selected
				if it.selected { vs.selected_item = it.id }
				else if vs.selected_item == it.id { vs.selected_item = FLAT_ITEM_NONE }
				return true
			}
			n += 1
		}
	}
	if cmd.action == .Import || cmd.action == .Combine {
		ok := cmd.action == .Import ? path_import(app,cmd.file) : path_combine(app,cmd.operation)
		if ok && app.headless { draw_adopt_strokes(app) }
		return ok
	}
	if cmd.action == .Point && cmd.tool == .Off && s.tool == .Nodes && cmd.drag == {} && vs.warp.owner == 0 {
		miss := false
		if draw_local_selection(app,cmd,&miss) { return !miss }
	}
	slots: []int
	if s.tool == .Nodes && draw_local_nodes(app) {
		c := &app.vector_cache.artwork
		if c.has_targets && cmd.action == .Transform && !cmd.whole {
			slots = c.node_slots[:]
			c.edit_slots = true
		}
	}
	reuse := draw_reuse_selection(app,cmd)
	entered := !reuse && cmd.action == .Tool && cmd.tool == .Nodes && s.tool == .Off && draw_local_selection(app,cmd)
	if !reuse && s.tool == .Nodes && (cmd.action == .Tool && cmd.tool == .Off && !cmd.parts_only ||
	                                cmd.action == .Mode && cmd.mode >= 1 && cmd.mode <= 5) {
		entered = draw_local_selection(app,cmd)
	}
	art: [dynamic]Draw_Curve
	if len(slots) > 0 {
		art = make([dynamic]Draw_Curve,0,len(slots),context.temp_allocator)
		for i in slots { append(&art,draw_from_item(&vs.items[i])) }
	} else if !reuse && !entered { art = draw_collect(vs) }
	if cmd.action == .Delete_Nodes || cmd.action == .Delete && s.tool == .Nodes {
		if s.tool != .Nodes { app_set_status(app,"Press V to select geometry before deleting"); return false }
		strokes,points := false,false
		for c in art {
			strokes = strokes || c.targets & EDIT_STROKE != 0
			points = points || c.targets & 15 != 0
		}
		if strokes && points { app_set_status(app,"Select either segments or points to delete"); return false }
		if !strokes && !points { app_set_status(app,"Select editable geometry to delete"); return false }
		if strokes {
			n := 0
			for it in vs.items {
				if it.kind == .Artwork && it.curve.targets & EDIT_STROKE != 0 { continue }
				vs.items[n] = it
				if it.kind == .Artwork { vs.items[n].curve.nodes = 0 }
				n += 1
			}
			resize(&vs.items,n)
			vs.selected_item = FLAT_ITEM_NONE
			vector_space_recompute_ids(vs)
			s.changed = true
			return true
		}
		for &c in art { c.targets = 0 }
		s.changed = draw_delete_nodes(app,art[:])
		return s.changed
	}
	invalid := false
	defer {
		if invalid {
			s.changed = false
			app_set_status(app,"Transform would collapse a curve")
		} else if cmd.action != .Delete && !reuse && !entered {
			if s.tool != .Nodes && s.changed { for &c in art { c.targets = 0 } }
			if s.tool != .Nodes && (s.changed || cmd.action == .Tool && s.tool == .Off) { path_expand(art[:]) }
			draw_commit(vs,art[:],slots)
		}
	}
	switch cmd.action {
	case .Import,.Combine,.Frame_Source,.Delete_Nodes,.Auto_Select: return false
	case .Connected:
		i := cmd.index
		if s.tool == .Nodes {
			if i < 0 { i,_ = draw_edit_hit(art[:],cmd.p,vs.zoom,s.mode) }
			if i < 0 || i >= len(art) || art[i].group != 0 { return false }
			vector_space_clear_selection(vs)
			draw_edit_select(art[:],1,cmd,i)
			s.mode = 1
		} else {
			if i < 0 || i >= len(art) { return false }
			if !cmd.additive { vector_space_clear_selection(vs) }
			if !cmd.additive { for &c in art { c.selected = false } }
			path_select(art[:],i,true)
		}
	case .Box,.All:
		if s.tool != .Nodes { return false }
		vector_space_clear_selection(vs)
		roots: []int
		if cmd.action == .Box { roots = draw_box_paths(app,art[:],cmd.crossing) }
		draw_edit_select(art[:],s.mode,cmd,roots=roots)
	case .Transform:
		if s.tool == .Nodes {
			_,_,ok := draw_node_bounds(vs,slots=slots)
			if !ok { app_set_status(app,"Select geometry to transform"); return false }
		}
		for &c in art {
			r := path_preview(c,cmd,&invalid)
			if invalid { s.preview = {}; return false }
			if r != c { c = r; s.changed = true }
		}
		s.preview = {}
	case .Begin:
		if s.tool == .Pen {
			s.pressed = false
			s.pen_node,_,_,_ = draw_placement(vs,s,cmd.p,{},cmd.constrain,cmd.free)
		}
		s.down,s.pressed = cmd.p,true
	case .Tool:
		for &c in art {
			c.nodes = 0
			if cmd.tool == .Off || s.tool == .Nodes && cmd.tool == .Nodes { c.targets = 0 }
			if cmd.tool == .Nodes && s.tool != .Nodes && c.selected && c.group == 0 { c.targets = EDIT_STROKE }
		}
		if reuse {
			if cmd.tool == .Nodes { vs.selected_item = FLAT_ITEM_NONE }
		} else if cmd.tool == .Nodes && !entered {
			vector_space_clear_selection(vs)
			draw_resolve_edit(art[:])
		}
		s^ = {layer=s.layer,tool=cmd.tool,mode=1,join=s.join}
		if s.tool == .Off { app_set_status(app,"Arrange  /  Hybrid") }
		else { app_set_status(app,"Edit  /  %v    Esc cancel    Tab normal",s.tool) }
	case .Join_Style:
		if cmd.mode < 0 || cmd.mode > 2 { return false }
		s.join = Draw_Join(cmd.mode)
	case .Offset_Distance: unreachable()
	case .Mode:
		if cmd.mode < 1 || cmd.mode > (s.tool == .Nodes ? 5 : 3) { return false }
		if s.tool == .Nodes && cmd.mode != s.mode && !entered { draw_filter_nodes(art[:],cmd.mode) }
		s.mode,s.count,s.pressed = cmd.mode,0,false
		if s.tool == .Nodes { app_set_status(app,"Edit  /  %s",EDIT_NAMES[s.mode]) }
		else { app_set_status(app,"%v  /  Mode %d",s.tool,s.mode) }
	case .Layer:
		s.layer = cmd.layer
		for &c in art {
			if c.selected && c.layer != cmd.layer { c.layer = cmd.layer; s.changed = true }
		}
	case .Select:
		if cmd.index < -1 || cmd.index >= len(art) { return false }
		if s.tool == .Nodes {
			if cmd.index >= 0 && art[cmd.index].group != 0 {
				app_set_status(app,"Unbind artwork in Arrange before editing")
				return false
			}
			vector_space_clear_selection(vs)
			draw_edit_select(art[:],1,{action=.Connected,additive=cmd.additive},cmd.index)
			s.mode = 1
			return true
		}
		if !cmd.additive { for &seg in art { seg.selected = false }; vector_space_clear_selection(vs) }
		if cmd.index >= 0 {
			path_select(art[:],cmd.index,!cmd.additive || !art[cmd.index].selected)
		}
	case .Delete:
		for i := len(vs.items)-1; i >= 0; i -= 1 {
			if vs.items[i].kind == .Artwork && vs.items[i].selected { ordered_remove(&vs.items,i); s.changed = true }
		}
		if s.changed { vs.selected_item = FLAT_ITEM_NONE; vector_index_items(vs) }
	case .Copy:
		first := len(art)
		for &it in vs.items {
			if it.kind == .Part && it.selected { draw_contours(vs,&it,&art) }
		}
		if len(art) == first { app_set_status(app,"Select a part to copy its contours"); return false }
		vector_space_clear_selection(vs)
		for &c,i in art { c.selected = i >= first }
		s.changed = true
	case .Bind,.Unbind:
		for &c in art {
			if !c.selected { continue }
			for &it in vs.items {
				if cmd.action == .Bind {
					if !it.selected || it.kind != .Part || c.group != 0 || it.detached || it.part_group_id == 0 { continue }
					c = draw_pose(vs,&it,c,true)
					c.group = it.part_group_id
				} else {
					if c.group == 0 || !draw_match(&it,c.group) { continue }
					c = draw_pose(vs,&it,c)
					c.group = 0
				}
				s.changed = true
				break
			}
		}
		if !s.changed { app_set_status(app,"Select artwork and Shift-click its part to bind"); return false }
	case .Point:
		if cmd.tool != .Off && (cmd.tool != s.tool || !s.pending || s.pending_revision != vs.revision) {
			s.pending = false
			return false
		}
		p,drag,_,_ := draw_placement(vs,s,cmd.p,cmd.drag,cmd.constrain,cmd.free)
		s.pressed,s.pending = false,false
		switch s.tool {
		case .Off,.Prefix: return false
		case .Text:
			vector_space_clear_selection(vs)
			for &c in art { c.selected = false }
			vs.next_item_id += 1
			vs.selected_item = vs.next_item_id
			append(&vs.items, Flat_Item{
				id=vs.selected_item, kind=.Label, parent_id=FLAT_ITEM_NONE, host_sheet_id=FLAT_ITEM_NONE,
				pos_mm=p, text_height_mm=8, selected=true, name_str_id=str_pool_intern(&vs.str_pool,"Text"),
				token_str_id=str_pool_intern(&vs.str_pool,"Segoe UI"),
			})
			vector_space_recompute_ids(vs)
			s^ = {layer=s.layer, join=s.join, tool=.Off, changed=true}
			app_inspector_begin_edit(app,.Label_Text,vs.selected_item,"Text")
			app_set_status(app,"Enter: new line   Ctrl+Enter: apply   Esc: cancel")
		case .Profile:
			src := draw_profile_source(app)
			region: []Draw_Curve
			if !app.headless && len(src)>0 {
				result,_,ready := draw_solve(app,p,src,true)
				if !ready {
					s.pending,s.pending_point,s.pending_revision = true,p,vs.revision
					return true
				}
				region = result
				app.vector_cache.artwork.solve.tool = .Off
			} else { region = draw_profile(src,p) }
			if len(region) == 0 { app_set_status(app,"Click inside a closed profile"); return false }
			vector_space_clear_selection(vs)
			for &c in art { c.selected = false }
			for &c in region {
				c.group,c.nodes,c.selected,c.layer = 0,0,true,s.layer
				c.compound,c.island = vs.next_item_id+1,vs.next_item_id+1
			}
			append(&art,..region)
			s.changed = true
		case .Contours:
			curves := draw_pick_contours(app,p)
			if len(curves) == 0 { app_set_status(app,"Click a contour or the filled area of a part"); return false }
			vector_space_clear_selection(vs)
			for &c in art { c.selected,c.targets = false,0 }
			for &c in curves { c.targets = EDIT_STROKE }
			append(&art,..curves)
			draw_resolve_edit(art[:])
			s.tool,s.mode,s.changed = .Nodes,1,true
			app_set_status(app,"Copied %d segments  /  Tab normal",len(curves))
		case .Nodes:
			to := cmd.p+cmd.drag
			if !cmd.free && cmd.drag != {} { to = draw_snap(vs,to) }
			i,j := draw_edit_hit(art[:],cmd.p,vs.zoom,s.mode)
			if i < 0 && cmd.mode == 1 { return false }
			if i >= 0 && vs.warp.owner != 0 { vs.warp = {} }
			vector_space_clear_selection(vs)
			draw_edit_select(art[:],s.mode,cmd,i,j)
			if i >= 0 && cmd.drag != {} {
				delta := to-cmd.p
				if j >= 0 { delta = to-draw_points(art[i])[j] }
				for &c in art {
					r := draw_edit_curve(c,{action=.Transform,drag=delta,scale=1},&invalid)
					if invalid { return false }
					if r != c { c = r; s.changed = true }
				}
			}
		case .Trim,.Extend:
			idx,part := draw_pick(vs,cmd.p)
			if idx < 0 { app_set_status(app,"Pick artwork or copy a contour first"); return false }
			if part >= 0 { app_set_status(app,"Trim or extend the free source path"); return false }
			s.changed = draw_trim(&art,idx,cmd.p,s.mode,s.tool == .Extend)
			if !s.changed { app_set_status(app,"No intersection in that direction") }
		case .Mirror,.Offset:
			if !draw_selected(vs) {
				idx,target := draw_pick(vs,cmd.p)
				if idx < 0 || target >= 0 { app_set_status(app,"Select artwork or copy contours first"); return false }
				path_select(art[:],idx,true)
				return true
			}
			if s.tool == .Mirror && s.mode == 1 && s.count == 0 {
				s.p,s.count = p,1
				return true
			}
			if s.tool == .Mirror {
				if handled,mirrored := warp_mirror_selected(vs,s^,p); handled {
					reuse = true
					s.count,s.changed = 0,mirrored
					return mirrored
				}
			}
			if s.tool == .Offset && s.mode == 3 {
				for c in art {
					if c.selected && c.group != 0 { app_set_status(app,"Unbind artwork before replacing it"); return false }
				}
			}
			both := s.tool == .Offset && s.mode == 2
			out,other: []Draw_Curve
			src: []Draw_Curve
			if !app.headless && s.tool == .Offset { src = draw_selected_source(vs) }
			if len(src)>0 {
				ready: bool
				out,other,ready = draw_solve(app,p,src,true)
				if !ready {
					s.pending,s.pending_point,s.pending_revision = true,p,vs.revision
					return true
				}
				app.vector_cache.artwork.solve.tool = .Off
			} else {
				out = draw_transform(vs,s^,p,1)
				if both { other = draw_transform(vs,s^,p,-1) }
			}
			if both && len(out) == 0 { out,other = other,nil }
			if len(out) > 0 {
				replace := s.tool == .Offset && s.mode == 3
				j := 0
				for &c in art {
					if !c.selected || c.group != 0 { continue }
					if replace && j < len(out) { c = out[j] } else { c.selected = false }
					j += 1
				}
				if !replace {
					next := vs.next_item_id+1
					for copy_set in ([2][]Draw_Curve{out,other}) {
						tags := make(map[u32]u32,context.temp_allocator)
						for &curve in copy_set {
							path_retag_curve(&curve,&tags,next)
							next += 1
						}
						append(&art,..copy_set)
					}
				} else if j <= len(out) { append(&art,..out[j:]) }
				else {
					path_insert(vs,out,true)
					art = draw_collect(vs)
				}
				s.count,s.changed = 0,true
			}
			if !s.changed { app_set_status(app,"No offset at this distance. Check for collapsed or bound paths") }
		case .Line,.Rectangle,.Pen,.Circle,.Arc:
			if s.count == 0 {
				s.p,s.handle,s.count = p,p,1
				if s.tool == .Pen && s.mode != 2 { s.handle += drag }
				return true
			}
			if s.count == 1 && (s.tool == .Arc || (s.mode == 3 && (s.tool == .Rectangle || s.tool == .Circle))) {
				if draw_len(p-s.p) < 1e-8 { return false }
				s.q,s.count = p,2
				return true
			}
			curves,n := draw_construct(s^,p,drag)
			if n == 0 { app_set_status(app,"Degenerate geometry. Pick another point"); return false }
			vector_space_clear_selection(vs)
			for &seg in art { seg.selected = false }
			for &c in curves[:n] { c.selected = true; append(&art,c) }
			s.changed = true
			s.count = 0
			if s.tool == .Pen || s.tool == .Line && s.mode == 1 {
				s.p,s.handle,s.count = p,p,1
				if s.tool == .Pen && s.mode != 2 { s.handle += drag }
			}
		}
	}
	if s.changed { vs.revision += 1 }
	return true
}

draw_tool_key :: proc(key: int) -> Draw_Tool {
	switch key {
	case 'W': return .Line
	case 'B': return .Text
	case 'G': return .Rectangle
	case 'E': return .Pen
	case 'C': return .Circle
	case 'A': return .Arc
	case 'V': return .Nodes
	case 'T': return .Trim
	case 'X': return .Extend
	case 'S': return .Offset
	case 'F','P': return .Profile
	case 'R': return .Mirror
	}
	return .Off
}

draw_script :: proc(app: ^App_State,args: []string) -> bool {
	if len(args) == 0 { return false }
	c := Cmd_Draw{action=.Tool}
	switch args[0] {
	case "pattern_preview":
		app_begin_vector_pattern(app,{})
		return app.vec_pattern.active
	case "pattern_cancel":
		app_cancel_vector_pattern(app)
		return !app.vec_pattern.active
	case "import":
		if len(args) != 2 { return false }
		c = {action=.Import,file=args[1]}
	case "combine":
		if len(args) != 2 { return false }
		c.action = .Combine
		found := false
		for op in Path_Op {
			if strings.equal_fold(fmt.tprintf("%v",op),args[1]) { c.operation,found = op,true; break }
		}
		if !found { return false }
	case "auto":
		if len(args) != 2 { return false }
		for filter in Auto_Select {
			if strings.equal_fold(args[1],fmt.tprintf("%v",filter)) {
				return app_execute_command(app,Cmd_Draw{action=.Auto_Select,filter=filter})
			}
		}
		return false
	case "expect_selected":
		if len(args) != 2 { return false }
		n,ok := strconv.parse_int(args[1])
		count := 0
		for &it in app.vector_space.items {
			if it.selected || it.kind == .Artwork && it.curve.targets != 0 { count += 1 }
		}
		return ok && count == n
	case "hybrid","artwork","part": c = {action=.Tool,tool=args[0] == "artwork" ? .Nodes : .Off,parts_only=args[0] == "part"}
	case "tab": c = {action=.Tool,tool=app.draw.tool == .Off ? .Nodes : .Off}
	case "expect_edit": return app.draw.tool != .Off
	case "expect_normal": return app.draw.tool == .Off
	case "connected":
		if len(args) != 2 { return false }
		i,ok := strconv.parse_int(args[1])
		if !ok { return false }
		c = {action=.Connected,index=i}
	case "scale":
		if len(args) < 2 || len(args) > 3 { return false }
		k,ok := strconv.parse_f64(args[1])
		_,b,has := draw_node_bounds(&app.vector_space)
		whole := app.draw.tool != .Nodes
		pivot := (b.min+b.max)*0.5
		if whole {
			if it := selected_text(&app.vector_space); it != nil {
				if !ok || k <= 0 || math.is_nan(k) || math.is_inf(k) || len(args) != 2 { return false }
				return app_execute_command(app,Cmd_Set_Label_Height{item_id=it.id,text_height_mm=it.text_height_mm*k,centered=true})
			}
			if !path_scale_active(&app.vector_space) { return false }
			pivot,has = vector_space_selected_midpoint_mm(&app.vector_space)
		}
		if !ok || !has || k <= 0 || math.is_nan(k) || math.is_inf(k) { return false }
		c = {action=.Transform,p=pivot,scale=k,whole=whole}
		if len(args) == 3 {
			if args[2] != "x" && args[2] != "y" { return false }
			c.axis = args[2] == "x" ? .X : .Y
		}
	case "point","free":
		coords := args[1:]
		lock := len(coords) > 0 && coords[len(coords)-1] == "shift"
		if lock { coords = coords[:len(coords)-1] }
		if len(coords) != 2 && len(coords) != 4 { return false }
		v: [4]f64
		for tok,i in coords {
			x,ok := strconv.parse_f64(tok)
			if !ok || math.is_inf(x) || math.is_nan(x) { return false }
			v[i] = x
		}
		c = {action=.Point,p={v[0],v[1]},drag={v[2],v[3]},free=args[0]=="free",constrain=lock}
	case "1","2","3","4","5": c = {action=.Mode,mode=int(args[0][0]-'0')}
	case "all": c.action = .All
	case "expect_projection":
		if len(args) != 3 { return false }
		idx,ok := strconv.parse_int(args[1])
		n,valid := strconv.parse_int(args[2])
		if !ok || !valid { return false }
		source := -1
		for it,i in app.vector_space.items {
			if it.kind != .Artwork { continue }
			if idx == 0 { source = i; break }
			idx -= 1
		}
		if source < 0 { return false }
		count := 0
		for piece in path_display(&app.vector_space) { if piece.source == source && piece.target >= 0 { count += 1 } }
		return count == n
	case "expect_curve":
		if len(args) != 6 { return false }
		i,ok := strconv.parse_int(args[1])
		if !ok || i < 0 || i >= len(draw_collect(&app.vector_space)) { return false }
		r := draw_collect(&app.vector_space)[i]
		for actual,j in ([4]f64{r.a.x,r.a.y,r.b.x,r.b.y}) {
			expected,valid := strconv.parse_f64(args[2+j])
			if !valid || math.abs(actual-expected) > 1e-6 { return false }
		}
		return true
	case "select","expect":
		if len(args) != 2 { return false }
		n,ok := strconv.parse_int(args[1])
		if !ok { return false }
		if args[0] == "expect" { return len(draw_collect(&app.vector_space)) == n }
		c = {action=.Select,index=n,additive=true}
	case "clear": c = {action=.Select,index=-1}
	case "cut": c = {action=.Layer,layer=.Cut}
	case "score": c = {action=.Layer,layer=.Score}
	case "engrave": c = {action=.Layer,layer=.Engrave}
	case "delete": c.action = .Delete
	case "bind": c.action = .Bind
	case "unbind": c.action = .Unbind
	case "x": c.action = app.draw.tool == .Off ? .Delete : .Delete_Nodes
	case "copy": c.action = .Copy
	case "text_align":
		if len(args) != 2 { return false }
		value: u8
		switch args[1] {
		case "left":
		case "center": value = TEXT_CENTER
		case "right": value = TEXT_RIGHT
		case: return false
		}
		return app_execute_command(app,Cmd_Format_Text{mask=TEXT_ALIGN_MASK,value=value})
	case "font_menu":
		return app_execute_command(app,Cmd_Open_Font_Menu{query=strings.join(args[1:]," ",context.temp_allocator)})
	case "font":
		if len(args) < 2 { return false }
		return app_execute_command(app,Cmd_Format_Text{family=strings.join(args[1:]," ",context.temp_allocator)})
	case "text":
		if len(args) < 2 { return false }
		content,_ := strings.replace_all(strings.join(args[1:]," ",context.temp_allocator),"\\n","\n",context.temp_allocator)
		return app_execute_command(app,Cmd_Format_Text{content=content})
	case "expect_height":
		if len(args) != 2 { return false }
		h,ok := strconv.parse_f64(args[1])
		it := selected_text(&app.vector_space)
		return ok && it != nil && math.abs(it.text_height_mm-h) < 1e-6
	case "style","expect_style":
		if len(args) != 2 { return false }
		style,ok := strconv.parse_int(args[1])
		if !ok || style < 0 || style > 15 { return false }
		if args[0] == "expect_style" {
			vs := &app.vector_space
			i := vector_space_find_by_id(vs,vs.selected_item)
			return i >= 0 && vs.items[i].kind == .Label && vs.items[i].text_style == u8(style)
		}
		return app_execute_command(app,Cmd_Format_Text{mask=15,value=u8(style)})
	case "qC": c.tool = .Contours
	case "distance":
		if len(args) != 2 { return false }
		d,ok := parse_length_mm(args[1],app.draw.distance_mm)
		if !ok { return false }
		c = {action=.Offset_Distance,p={d,0}}
	case "corner","round","bevel":
		c.action = .Join_Style
		if args[0] == "round" { c.mode = 1 }
		if args[0] == "bevel" { c.mode = 2 }
	case "frame_source":
		if len(args) != 2 { return false }
		i,ok := strconv.parse_int(args[1])
		if !ok || i < 0 { return false }
		c = {action=.Frame_Source,index=i}
	case "esc": c.tool = app.draw.tool == .Off ? .Off : .Nodes
	case "q": c.tool = .Prefix
	case:
		if len(args[0]) != 2 || args[0][0] != 'q' { return false }
		c.tool = draw_tool_key(int(args[0][1])-32)
		if c.tool == .Off { return false }
	}
	return app_execute_command(app,c)
}

// Expand bindings only in the immutable export snapshot. The same world
// curves determine the document bounds and the output entities.
draw_world :: proc(vs: ^Vector_Space_State) -> []Draw_Curve {
	out := make([dynamic]Draw_Curve,0,vector_space_count_kind(vs,.Artwork),context.temp_allocator)
	for c in draw_collect(vs) {
		if c.group == 0 { append(&out,c); continue }
		for &it in vs.items {
			if draw_match(&it,c.group) { append(&out,draw_pose(vs,&it,c)) }
		}
	}
	return out[:]
}

draw_export :: proc(sb: ^strings.Builder,vs: ^Vector_Space_State,box: BBox2_f64,svg: bool) {
	names := [Proj_Layer]string{.Cut="OUTER",.Score="SCORE",.Engrave="ENGRAVE"}
	colors := [Proj_Layer]string{.Cut="#000000",.Score="#16A34A",.Engrave="#9333EA"}
	aci := [Proj_Layer]int{.Cut=7,.Score=3,.Engrave=6}
	for curve in draw_world(vs) {
		c := curve
		for p in ([4]^Vec2_f64{&c.a,&c.b,&c.u,&c.v}) {
			p.x -= box.min.x
			p.y = svg ? p.y-box.min.y : box.max.y-p.y
		}
		name,col := names[c.layer],aci[c.layer]
		r := draw_len(c.a-c.u)
		if svg {
			fmt.sbprintf(sb,"  <path data-layer=\"%s\" fill=\"none\" stroke=\"%s\" stroke-width=\"%.2f\" d=\"M %.6f %.6f ",name,colors[c.layer],c.layer == .Engrave ? 0.15 : 0.2,c.a.x,c.a.y)
			switch c.kind {
			case .Line: fmt.sbprintf(sb,"L %.6f %.6f",c.b.x,c.b.y)
			case .Cubic: fmt.sbprintf(sb,"C %.6f %.6f %.6f %.6f %.6f %.6f",c.u.x,c.u.y,c.v.x,c.v.y,c.b.x,c.b.y)
			case .Circle,.Arc:
				if c.kind == .Circle {
					mid := 2*c.u-c.a
					fmt.sbprintf(sb,"A %.6f %.6f 0 0 %d %.6f %.6f ",r,r,int(curve.v.x>0),mid.x,mid.y)
				}
				fmt.sbprintf(sb,"A %.6f %.6f 0 %d %d %.6f %.6f",r,r,int(c.kind == .Arc && math.abs(curve.v.x)>math.PI),int(curve.v.x>0),c.b.x,c.b.y)
			}
			fmt.sbprint(sb,"\" />\n")
		} else {
			switch c.kind {
			case .Line,.Cubic:
				pts := make([dynamic]Vec2_f64,0,2,context.temp_allocator)
				append(&pts,c.a)
				if c.kind == .Line { append(&pts,c.b) }
				else { cubic_bezier_flatten(c.a,c.u,c.v,c.b,NURBS_CHORD_TOL_MM,&pts) }
				for i in 1 ..< len(pts) {
					a,b := pts[i-1],pts[i]
					fmt.sbprintf(sb,"0\nLINE\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n11\n%.6f\n21\n%.6f\n31\n0.0\n",name,col,a.x,a.y,b.x,b.y)
				}
			case .Arc,.Circle:
				fmt.sbprintf(sb,"0\n%s\n8\n%s\n62\n%d\n10\n%.6f\n20\n%.6f\n30\n0.0\n40\n%.6f\n",c.kind == .Arc ? "ARC" : "CIRCLE",name,col,c.u.x,c.u.y,r)
				if c.kind == .Arc {
					a,b := normalize_angle_2pi(draw_angle(c.a-c.u)),normalize_angle_2pi(draw_angle(c.b-c.u))
					if curve.v.x > 0 { a,b = b,a }
					fmt.sbprintf(sb,"50\n%.6f\n51\n%.6f\n",a*180/math.PI,b*180/math.PI)
				}
			}
		}
	}
}

draw_inspector :: proc(app: ^App_State,panel: u32) {
	ui,vs,s := &app.ui,&app.vector_space,&app.draw
	cache := &app.vector_cache.artwork
	cached := s.tool == .Off && (app.gpu_preview || !app.vec_transform_active) && draw_retained_valid(cache,vs) || s.tool == .Nodes && draw_local_nodes(app)
	selected := cached ? cache.selected : draw_selected(vs)
	if s.tool == .Off {
		if !selected { return }
		if idx := warp_selected(vs); idx >= 0 {
			m: Warp_Mesh
			if warp_read(vs,&vs.items[idx],&m) && m.suspended == 0 { return }
		}
	}
	if s.tool == .Nodes && !selected { return }
	ui_section_header(ui,fmt.tprintf("draw_hdr_%d",panel),"ARTWORK",fmt.tprintf("%d",cached ? cache.count : vector_space_count_kind(vs,.Artwork)),.Sheet)
	if s.tool == .Offset {
		ed := &app.offset_edit
		if ed.active {
			box := ui_text_input_box(ui,fmt.tprintf("offset_%d",panel),&ed.input,"Distance ","","mm",true,ui_em(ui,1.8,1))
			ed.rect = box.rect
		} else {
			value := s.distance_mm == 0 ? "Auto" : fmt.tprintf("%g mm",s.distance_mm)
			box := ui_make_box(ui,fmt.tprintf("Distance   %s###draw_distance_%d",value,panel),{.Clickable,.Draw_Text,.Draw_Background,.Draw_Hot_Effects,.Clip})
			box.pref_size = {ui_pct(1,0),ui_em(ui,1.8,1)}
			box.hover_cursor = .Size_WE
			box.bg_color,box.hot_bg_color,box.text_color = 0,ui_theme_color(ui,.Button_Hot),ui_theme_color(ui,.Text)
			sig := ui_signal_from_box(ui,box)
			if sig.pressed { ed.original = s.distance_mm }
			dx := ui.input.mouse_pos.x-ui.drag_start_pos.x
			if (sig.dragging || sig.released) && (ed.scrubbing || math.abs(dx) >= 3) {
				ed.scrubbing = !sig.released
				app_push_command(app,Cmd_Draw{action=.Offset_Distance,p={max(0,ed.original+0.01*f64(math.round(dx))),0}})
			} else if sig.clicked {
				ed.active,ed.rect = true,box.rect
				ui_text_input_set(&ed.input,fmt.tprintf("%g",s.distance_mm))
				ed.input.mark,ed.input.cursor = 0,ed.input.len
			}
		}
		for style in Draw_Join {
			if ui_icon_button(ui,fmt.tprintf("%v###draw_join_%d_%d",style,panel,int(style)),.None,s.join==style,false,true).clicked {
				app_push_command(app,Cmd_Draw{action=.Join_Style,mode=int(style)})
			}
		}
	}
	layer := s.layer
	if cached {
		layer = cache.layer
	} else if selected {
		for &it in vs.items {
			if it.kind == .Artwork && it.selected { layer = it.curve.layer; break }
		}
	}
	for op in ([3]Proj_Layer{.Cut,.Score,.Engrave}) {
		if ui_icon_button(ui,fmt.tprintf("%v###draw_layer_%d_%d",op,panel,int(op)),.None,layer==op,false,true).clicked {
			app_push_command(app,Cmd_Draw{action=.Layer,layer=op})
		}
	}
}

draw_segment_quad :: proc(ui: ^UI_State,clip: Rect,a,b: Vec2,color: u32) {
	ui_push_quad(&ui.draw_list,draw_line_quad(clip,a,b,color))
}

draw_line_quad :: proc(clip: Rect,a,b: Vec2,color: u32) -> UI_Quad {
	return UI_Quad{
		rect={min(a.x,b.x)-2,min(a.y,b.y)-2,max(a.x,b.x)+2,max(a.y,b.y)+2},
		clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},uv_rect={a.x,a.y,b.x,b.y},flags_border=16,color=color,
	}
}

draw_marker :: proc(ui: ^UI_State,clip: Rect,p: Vec2,col: u32) {
	x,y := math.round(p.x),math.round(p.y)
	ui_push_quad(&ui.draw_list,UI_Quad{rect={x-3,y-3,x+3,y+3},clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},color=col})
}

arrange_layer_color :: proc(layer: Proj_Layer) -> u32 {
	switch layer {
	case .Cut: return pack_rgba8(196,196,206,255)
	case .Score: return pack_rgba8(52,211,153,255)
	case .Engrave: return pack_rgba8(192,132,252,255)
	}
	return 0
}

// Edge records share the UI stream with a bounding quad. The pixel shader
// evaluates parity, including holes, without CPU triangulation.
draw_fill :: proc(app: ^App_State,vr: Rect,edges: []Draw_Curve,color: u32,mask := [2]int{},retain := false) -> [2]int {
	return draw_encode_fill(&app.vector_space,&app.ui.draw_list,vr,edges,color,mask,retain)
}

draw_encode_fill :: proc(vs: ^Vector_Space_State,dl: ^UI_Draw_List,vr: Rect,edges: []Draw_Curve,color: u32,mask: [2]int,retain: bool,sort_y := true,out_proj: ^[dynamic]int = nil) -> [2]int {
	if len(edges) == 0 { return {} }
	ui_reserve_quads(dl,len(edges)+1)
	first := dl.count
	lo,hi := Vec2{vr.x1,vr.y1},Vec2{vr.x0,vr.y0}
	for c in edges {
		a,b := vector_mm_to_screen(vs,vr,c.a),vector_mm_to_screen(vs,vr,c.b)
		u,v := vector_mm_to_screen(vs,vr,c.u),vector_mm_to_screen(vs,vr,c.v)
		q := UI_Quad{flags_border=256,color=u32(c.kind),rect={a.x,a.y,b.x,b.y},uv_rect={u.x,u.y,v.x,v.y}}
		if c.kind == .Arc || c.kind == .Circle {
			q.uv_rect.z,q.uv_rect.w = f32(draw_angle(c.a-c.u)+min(c.v.x,0.0)),f32(math.abs(c.v.x))
			q.corner_radius = f32(draw_len(c.a-c.u))*vs.zoom
		}
		box := draw_bounds(c)
		l,h := vector_mm_to_screen(vs,vr,box.min),vector_mm_to_screen(vs,vr,box.max)
		q.clip_rect = {l.y,h.y,h.x,0}
		if dl.count == first { lo,hi = l,h }
		lo,hi = {min(lo.x,l.x),min(lo.y,l.y)},{max(hi.x,h.x),max(hi.y,h.y)}
		ui_push_quad(dl,q)
	}
	last := dl.count
	if !retain && (hi.x <= vr.x0 || hi.y <= vr.y0 || lo.x >= vr.x1 || lo.y >= vr.y1) { dl.count = first; return {} }
	// Even-odd parity is commutative. Sort fill edges by Y-min before building
	// power-of-2 Y-interval skip runs so the GPU skips >98% of edges in O(log N).
	if sort_y && last-first >= 64 {
		span_quads := dl.quads[first:last]
		if out_proj != nil {
			n := len(span_quads)
			Entry :: struct { y: f32, idx: int }
			entries := make([]Entry, n, context.temp_allocator)
			for q, i in span_quads { entries[i] = {q.clip_rect.x, i} }
			slice.sort_by(entries, proc(a, b: Entry) -> bool { return a.y < b.y })
			sorted := make([]UI_Quad, n, context.temp_allocator)
			resize(out_proj, n)
			for e, i in entries {
				sorted[i] = span_quads[e.idx]
				out_proj^[e.idx] = i
			}
			copy(span_quads, sorted)
		} else {
			slice.sort_by(span_quads, proc(a, b: UI_Quad) -> bool { return a.clip_rect.x < b.clip_rect.x })
		}
	} else if out_proj != nil {
		clear(out_proj)
	}
	// Store conservative Y intervals for aligned runs in otherwise unused
	// fields. Relative lengths survive copying, merging and inverse previews.
	if last-first >= 64 {
		for width := 2; width <= last-first; width *= 2 {
			for j := first; j+width <= last; j += width {
				a,b := &dl.quads[j],&dl.quads[j+width/2]
				y0,y1 := a.clip_rect.x,a.clip_rect.y
				if width == 2 {
					y0,y1 = min(y0,b.clip_rect.x),max(y1,b.clip_rect.y)
				} else {
					y0 = min(transmute(f32)a.border_color,transmute(f32)b.border_color)
					y1 = max(a.clip_rect.w,b.clip_rect.w)
				}
				a.border_color,a.clip_rect.w = transmute(u32)y0,y1
				a.color = (a.color & 3) | (u32(width)<<2)
			}
		}
	}
	// Aligned skip runs only use even records. Index 128 horizontal bands
	// in odd records, with relative offsets so copied spans remain valid.
	// Both cursors advance monotonically through the Y-sorted edges.
	if sort_y && last-first >= 512 && hi.y > lo.y {
		a := dl.quads[first:last]
		scale := 128.0/max(hi.y-lo.y,0.001)
		a[1].border_color,a[1].clip_rect.w = u32(len(a)),lo.y
		a[3].clip_rect.w = scale
		left,right := 0,0
		for band in 0 ..< 128 {
			// Pad for rounding differences between CPU and shader coordinates.
			for left < len(a) && (a[left].clip_rect.y-lo.y)*scale < f32(band)-0.01 { left += 1 }
			for right < len(a) && (a[right].clip_rect.x-lo.y)*scale <= f32(band+1)+0.01 { right += 1 }
			a[5+2*band].border_color,a[5+2*band].clip_rect.w = u32(left),f32(right)
		}
	}
	ui_push_quad(dl,UI_Quad{flags_border=128,color=color,clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},
		rect={lo.x,lo.y,hi.x,hi.y},uv_rect={f32(first),f32(last),f32(mask.x),f32(mask.y)}})
	return {first,last}
}

// Pair coincident ends in source order so later retraced strokes cannot
// interrupt a closed outline. Remove each open chain from the fill copy.
draw_closed_edges :: proc(edges: []Draw_Curve,ids: []int = nil,slots: []int = nil) -> []Draw_Curve {
	links,_ := draw_links(edges,pair_only=true)
	for mate,k in links {
		if mate != -1 || edges[k/2].kind == .Circle { continue }
		for j := k; j >= 0; {
			next := links[j~1]
			links[j],links[j~1] = -2,-2
			j = next
		}
	}
	n := 0
	for c,i in edges {
		if links[2*i] == -2 { continue }
		edges[n] = c
		if ids != nil { ids[n] = ids[i] }
		if slots != nil { slots[n] = slots[i] }
		n += 1
	}
	return edges[:n]
}

@(test)
test_engrave_retraced_outline :: proc(t: ^testing.T) {
	edges := [?]Draw_Curve{
		{a={0,0},b={5,0}}, {a={5,0},b={5,5}}, {a={5,5},b={0,0}},
		{a={5,5},b={5,0}}, {a={5,0},b={0,0}},
		{a={1,1},b={2,1}}, {kind=.Circle,a={3,2},u={3,1}},
	}
	closed := draw_closed_edges(edges[:])
	testing.expect(t,len(closed) == 4 && closed[3].kind == .Circle)
}

// Store complete world-space contours. Mask indices here refer to an earlier
// material contour, never to a camera-dependent UI buffer offset.
Draw_Fill_Group :: struct {
	slot: int,
	item_id: u32,
	box: BBox2_f64,
	first, last, mask: int,
	span: [2]int,
	color: u32,
	position: Vec2_f64,
	rotation: f64,
	projection_hash: u64,
	has_engraving: bool,
}

// Material masks form a prefix. Selection and artwork changes leave the
// positioned cut contours intact even when every projected copy changes.
draw_keep_materials :: proc(c: ^Draw_Retained,n: int) {
	if n == len(c.groups) { return }
	end := n > 0 ? c.groups[n-1].last : 0
	resize(&c.edges,end)
	resize(&c.groups,n)
}

draw_batch_fill :: proc(app: ^App_State,vr: Rect,cache: ^Draw_Retained,edges: []Draw_Curve,color: u32,mask := [2]int{}) -> [2]int {
	if cache == nil { return draw_fill(app,vr,edges,color,mask) }
	if len(edges) == 0 { return {} }
	group := Draw_Fill_Group{first=len(cache.edges),color=color,mask=mask.y}
	valid := false
	for edge in edges {
		box := draw_bounds(edge)
		bbox2_expand_point(&group.box,box.min,&valid)
		bbox2_expand_point(&group.box,box.max,&valid)
	}
	append(&cache.edges,..edges)
	group.last = len(cache.edges)
	append(&cache.groups,group)
	return {0,len(cache.groups)}
}

draw_fills :: proc(app: ^App_State,vr: Rect,pieces: []Path_Piece,preview: ^Vector_Space_State = nil,free_fill := true,cache: ^Draw_Retained = nil,slots: []int = nil,base := -1) {
	begin := timer_start()
	defer { if app != nil { app.profiler.sample.fill += timer_elapsed_ms(begin) } }
	cached := cache
	if cached == nil { cached = &app.vector_cache.artwork }
	vs := preview != nil ? preview : &app.vector_space
	masks := make([][2]int,len(vs.items),context.temp_allocator)
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	engrave := pack_rgba8(176,101,246,98)
	// Slot zero is free artwork. Each component has a separate material mask.
	// Accumulate closed contours before blending so nesting toggles coverage.
	batches := make([][dynamic]Draw_Curve,len(vs.items)+1,context.temp_allocator)
	defer {
		for &batch,i in batches {
			if len(batch) == 0 { continue }
			mask: [2]int
			if i > 0 { mask = masks[i-1] }
			span := draw_batch_fill(app,vr,cache,batch[:],engrave,mask)
			if i > 0 && i <= len(slots) && cached.free_preview {
				ref := &cached.part_fills[slots[i-1]]
				if cache != nil { ref.engraving = span.y }
				else if base >= 0 && ref.engraving > 0 && span.y > 0 {
					old := cached.groups[ref.engraving-1].span
					if old.y > 0 { draw_merge_fill(&app.ui.draw_list,base+old.y,span.y) }
				}
			}
		}
	}
	has_engrave := false
	materials := 0
	for &it,i in vs.items {
		if it.kind == .Artwork && it.curve.layer == .Engrave { has_engrave = true }
		if it.kind != .Part { continue }
		if base >= 0 {
			ref := cached.part_fills[slots[i]].mask
			if ref > 0 {
				span := cached.groups[ref-1].span
				if span.y > 0 { masks[i] = span+[2]int{base,base} }
			}
			continue
		}
		_,current := flat_visible_projections(&it,false,{})
		if app != nil { _,current = flat_visible_projections(&it,app.diff.active,app.diff.mode) }
		if current == PROJ_ID_NONE { continue }
		view := it
		view.proj_id = current
		if preview == nil && app.gpu_preview { draw_preview_pose(app,&view) }
		pos,rotation := flat_item_world_pose(vs,&view)
		size := flat_item_local_size_mm(vs,&view)
		if cache == nil && vector_offscreen(vr,vector_mm_to_screen(vs,vr,pos+size*0.5),size,vs.zoom) { continue }
		hash: u64
		if cache != nil {
			slot := proj_pool_slot(&vs.proj_pool,current)
			if slot < 0 { continue }
			hash = vs.proj_pool.hashes[slot]
			if materials < len(cache.groups) {
				g := &cache.groups[materials]
				if g.mask == 0 && g.projection_hash == hash && g.position == pos && g.rotation == rotation {
					g.slot,g.item_id = slots[i],it.id
					materials += 1
					masks[i] = {0,materials}
					if cache.free_preview { cache.part_fills[slots[i]].mask = materials }
					if !g.has_engraving { continue }
				} else { draw_keep_materials(cache,materials) }
			}
		}
		contour_start := timer_start()
		if masks[i].y == 0 {
			clear(&edges)
			draw_contours(vs,&view,&edges,true)
			if app != nil { app.profiler.sample.contour += timer_elapsed_ms(contour_start) }
			masks[i] = draw_batch_fill(app,vr,cache,edges[:],pack_rgba8(132,153,183,54))
			if cache != nil && masks[i].y > 0 {
				g := &cache.groups[materials]
				g.position,g.rotation,g.projection_hash = pos,rotation,hash
				g.slot,g.item_id = slots[i],it.id
				materials += 1
				if cache.free_preview { cache.part_fills[slots[i]].mask = materials }
			}
		}
		clear(&edges)
		contour_start = timer_start()
		draw_contours(vs,&view,&edges,true,.Engrave)
		if app != nil { app.profiler.sample.contour += timer_elapsed_ms(contour_start) }
		if len(edges) > 0 && masks[i].y > 0 {
			if cache != nil { cache.groups[materials-1].has_engraving = true }
			batches[i+1] = make([dynamic]Draw_Curve,0,len(edges),context.temp_allocator)
			append(&batches[i+1],..edges[:])
		}
	}
	if cache != nil { draw_keep_materials(cache,materials) }
	if !has_engrave || len(pieces) == 0 { return }
	// Index the complete source outlines once. A projected span only identifies
	// a placement. Its open ends must never be closed across a hole.
	art := draw_collect(vs)
	ids := path_ids(art[:])
	lookup := make([]int,len(vs.items),context.temp_allocator)
	head := make([]int,len(art),context.temp_allocator)
	next := make([]int,len(art),context.temp_allocator)
	n := 0
	for it,i in vs.items {
		if it.kind != .Artwork { continue }
		lookup[i] = n
		if preview == nil { art[n] = path_preview(art[n],app.draw.preview) }
		if art[n].layer == .Engrave {
			root := ids[n]
			next[n],head[root] = head[root],n+1
		}
		n += 1
	}
	seen := make(map[[3]int]bool,context.temp_allocator)
	for piece in pieces {
		if piece.curve.layer != .Engrave { continue }
		if !free_fill && piece.target < 0 { continue }
		root := ids[lookup[piece.source]]
		key := [3]int{root,piece.origin,piece.target}
		if seen[key] { continue }
		seen[key] = true
		if piece.target >= 0 && masks[piece.target].y == 0 { continue }
		clear(&edges)
		for j := head[root]; j != 0; j = next[j-1] {
			c := art[j-1]
			if piece.origin != piece.target {
				if piece.origin >= 0 { c = draw_pose(vs,&vs.items[piece.origin],c,true) }
				c = draw_pose(vs,&vs.items[piece.target],c)
			}
			c.group = 0
			append(&edges,c)
		}
		// The head/next list visits the newest source edge first.
		slice.reverse(edges[:])
		contour_start: Timer
		if app != nil && app.profiler.recording { contour_start = timer_start() }
		closed := draw_closed_edges(edges[:])
		if app != nil && app.profiler.recording { app.profiler.sample.contour += timer_elapsed_ms(contour_start) }
		if len(closed) == 0 { continue }
		batch := &batches[piece.target+1]
		if batch^ == nil { batch^ = make([dynamic]Draw_Curve,0,len(edges),context.temp_allocator) }
		append(batch,..closed)
	}
}

draw_curve_quad :: proc(vr: Rect,c: Draw_Curve,a,b,u,v: Vec2,col: u32,zoom: f32) -> UI_Quad {
	q := UI_Quad{clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=col}
	switch c.kind {
	case .Line: return draw_line_quad(vr,a,b,col)
	case .Cubic:
		q.flags_border = 64
		q.rect = {a.x,a.y,b.x,b.y}
		q.uv_rect = {u.x,u.y,v.x,v.y}
	case .Arc,.Circle:
		r := f32(draw_len(c.a-c.u))*zoom
		start := draw_angle(c.a-c.u)+min(c.v.x,0.0)
		q.flags_border,q.corner_radius = 32,r
		q.rect = {u.x-r-2,u.y-r-2,u.x+r+2,u.y+r+2}
		q.uv_rect = {u.x,u.y,f32(start),f32(math.abs(c.v.x))}
	}
	return q
}

draw_curve_ui :: proc(app: ^App_State,vr: Rect,c: Draw_Curve,preview := false,projected := false,offset := Vec2_f64{},preview_color: u32 = 0, stroke := true, controls := true) {
	ui,vs := &app.ui,&app.vector_space
	a,b := vector_mm_to_screen(vs,vr,c.a+offset),vector_mm_to_screen(vs,vr,c.b+offset)
	u,v := vector_mm_to_screen(vs,vr,c.u+offset),vector_mm_to_screen(vs,vr,c.v+offset)
	col := arrange_layer_color(c.layer)
	if c.selected { col = ui_theme_color(ui,.Selection_Outline) }
	if projected && app.draw.tool != .Off { col = (col & 0x00ffffff) | 0x55000000 }
	if preview { col = preview_color != 0 ? preview_color : pack_rgba8(244,244,250,220) }
	q := draw_curve_quad(vr,c,a,b,u,v,col,vs.zoom)
	if stroke { ui_push_quad(&ui.draw_list,q) }
	if controls && app.draw.tool != .Off && app.draw.tool != .Contours && app.draw.tool != .Profile && !preview && !projected && c.group == 0 && !c.warp_output {
		if c.kind == .Cubic && (app.draw.tool != .Nodes || app.draw.mode == 1 || app.draw.mode == 3) {
			draw_segment_quad(ui,vr,a,u,pack_rgba8(130,155,185,180))
			draw_segment_quad(ui,vr,b,v,pack_rgba8(130,155,185,180))
		}
		for pt,j in ([4]Vec2{a,b,u,v}) {
			if !draw_node_allowed(c,j,app.draw.tool == .Nodes ? app.draw.mode : 1) { continue }
			selected := c.nodes & (u8(1)<<uint(j)) != 0
			tint := selected ? pack_rgba8(255,180,64,255) : pack_rgba8(148,196,244,255)
			x,y := math.round(pt.x),math.round(pt.y)
			mark := UI_Quad{rect={x-3,y-3,x+3,y+3},uv_rect={pt.x,pt.y,0,0},clip_rect=q.clip_rect,color=tint}
			if j >= 2 { mark.corner_radius = 3 }
			if !selected { mark.color,mark.border_color,mark.flags_border = pack_rgba8(22,27,35,255),tint,16<<16 }
			ui_push_quad(&ui.draw_list,mark)
			if app.profiler.freshness && selected && app.vec_transform_active && app.draw.tool == .Nodes {
				p := &app.profiler
				if p.submitted_count < len(p.submitted) {
					p.submitted[p.submitted_count] = ui.draw_list.quads[ui.draw_list.count-1].uv_rect.xy
					p.submitted_count += 1
				}
			}
		}
	}
}

// The middle record of each range carries its subtree bounds. A miss
// skips the entire range, including curves outside the current camera.
Draw_Extent :: struct {
	box, subtree: BBox2_f64,
	slot, root: int,
}

// Keep one even-odd fill per material. The stationary records already live
// in the frame stream, so only the combined span and its bounds change.
draw_merge_fill :: proc(dl: ^UI_Draw_List,old,last: int) {
	if old >= last || last >= dl.count { return }
	q := dl.quads[last]
	n := old-int(dl.quads[old].uv_rect.x)
	if n <= 0 { return }
	ui_reserve_quads(dl,n)
	prev := &dl.quads[old]
	copy(dl.quads[last:last+n],dl.quads[old-n:old])
	q.uv_rect.y += f32(n)
	q.rect.x,q.rect.y = min(q.rect.x,prev.rect.x),min(q.rect.y,prev.rect.y)
	q.rect.z,q.rect.w = max(q.rect.z,prev.rect.z),max(q.rect.w,prev.rect.w)
	prev.flags_border = 256
	dl.quads[last+n] = q
	dl.count += n
}

Draw_Part_Fill :: struct {
	box: BBox2_f64,
	mask, engraving: int,
}

Draw_Projection_Job :: struct {
	baked: ^Draw_Retained,
	load_source: ^Vector_Space_State,
	originals: [dynamic]Draw_Curve,
	selection_color: u32,
	slots: [dynamic]int,
	active_count: int,
	view: Vector_Space_State,
	lane_pieces: [MAX_LANES][]Path_Piece,
	offsets: [MAX_LANES]int,
	result: [dynamic]Path_Piece,
	generation: u64,
	elapsed: f64,
}

// The loader owns the entire drawing until its release store. Lane zero's
// compact projection view borrows the loaded pools and lives only for this job.
draw_prepare_scene :: proc(vs: ^Vector_Space_State,cache: ^Vector_Cache,selection_color: u32, rebuild: ^Draw_Rebuild = nil) {
	c := &cache.artwork
	job := &c.projection
	// Index immutable artwork in parallel with picking and the outliner.
	// Picking may grow the label cache, so synchronize before copying vs.
	if lane_idx() == 0 { draw_retain_sources(vs,c,worker=true) }
	lane_sync()
	// The tree writes only subtree bounds. The reverse map reads only slots.
	if len(c.extents) > 0 {
		if lane_idx() == 0 { draw_index_slots(c) }
		if lane_idx() == min(1,lane_count()-1) { draw_extent_build(c.extents[:]) }
	}
	lane_sync()
	preview: ^App_State
	if lane_idx() == 0 {
		alloc := context.temp_allocator
		active := c.slots[:]
		if c.dragging {
			// Only the worker's private view and pose participate in this bake.
			preview = new(App_State,context.temp_allocator)
			preview.vector_space = vs^
			pose := rebuild.pose
			preview.draw.preview = pose
			preview.vec_transform_mode,preview.preview_delta = Vec_Transform_Mode(pose.mode),pose.drag
			preview.vec_rot_pivot_mm,preview.vec_rot_snapped_deg = pose.p,pose.angle
			preview.vec_spacing_scale,preview.vec_axis_lock = pose.scale,pose.axis
			active = draw_partition(vs,c,true)
			alloc = vs.allocator
		}
		view,hits := draw_projection_inputs(vs,c,active,preview,alloc=alloc)
		if c.dragging {
			view = {items=view.items,allocator=alloc,zoom=vs.zoom,pan_mm=vs.pan_mm,proj_pool=vs.proj_pool}
		}
		job^ = {view=view,baked=c,load_source=c.dragging ? nil : vs,selection_color=selection_color,
		        active_count=len(active),slots=make([dynamic]int,0,len(view.items),alloc),
		        result=make([dynamic]Path_Piece,alloc)}
		append(&job.slots,..active)
		append(&job.slots,..hits)
		c.projected_origin = -vs.pan_mm
	}
	lane_sync()
	draw_project_worker(job)
	lane_sync()
	if lane_idx() == 0 {
		c.partitioned = true
		if c.dragging {
			job.baked = nil
			c.projection_pose,c.visible_pose = rebuild.pose,rebuild.pose
			// Transfer the private pool after all projection lanes have finished.
			vs.proj_pool = {}
			// Encode the camera-specific fills and stationary strokes in worker scratch.
			preview.vector_cache.artwork = c^
			preview.ui.theme.colors[.Selection_Outline] = selection_color
			if c.nodes { preview.draw.tool,preview.draw.mode = .Nodes,c.node_mode }
			draw_refresh_camera(preview,rebuild.vr)
			c^ = preview.vector_cache.artwork
		} else { job^ = {} }
	}
}

draw_project_worker :: proc(data: rawptr) {
	job := cast(^Draw_Projection_Job)data
	when ODIN_TEST { arrange_wait_gate(nil) }
	start := timer_start()
	i := lane_idx()
	pieces := path_project(&job.view,retained=true,parallel_parts=true)
	job.lane_pieces[i] = pieces
	lane_sync()
	if i == 0 {
		n := 0
		for part,j in job.lane_pieces[:lane_count()] {
			job.offsets[j] = n
			n += len(part)
		}
		resize(&job.result,n)
	}
	lane_sync()
	offset := job.offsets[i]
	copy(job.result[offset:offset+len(pieces)],pieces)
	lane_sync()
	b := job.baked
	if i == 0 { draw_bake_projection(job) }
	lane_sync()
	if len(b.replica_bounds) >= 256 {
		lo, hi := lane_range(len(b.replica_bounds))
		for k in lo ..< hi {
			b.replica_bounds[k] = Draw_Extent{box = draw_bounds(b.replicas[k]), slot = k}
		}
		lane_sync()
		if i == 0 { draw_extent_build(b.replica_bounds[:]) }
		lane_sync()
	}
	if len(b.projected) > 0 || len(b.strokes) > 0 { draw_encode_projection(job) }
	if i == 0 { job.elapsed = timer_elapsed_ms(start) }
}

draw_bake_projection :: proc(job: ^Draw_Projection_Job) {
	b := job.baked
	draw_fills(nil,{},job.result[:],&job.view,false,b,job.slots[:job.active_count])
	// A partial edit can open or close a loop. Resolve the affected free
	// contours from this same immutable pose, together with the replicas.
	clear(&b.moving_closed)
	if b.moving_fill {
		moving := make([dynamic]Draw_Curve,context.temp_allocator)
		for &it in job.view.items[:job.active_count] {
			if it.kind == .Artwork && it.curve.group == 0 && it.curve.layer == .Engrave {
				append(&moving,draw_from_item(&it))
			}
		}
		append(&b.moving_closed,..draw_closed_edges(moving[:]))
	}
	clear(&b.replicas)
	clear(&b.replica_slots)
	clear(&b.replica_bounds)
	for piece in job.result {
		if piece.target < 0 { continue }
		curve := piece.curve
		curve.selected = false
		append(&b.replicas,curve)
		append(&b.replica_slots,[2]int{job.slots[piece.source],job.slots[piece.target]})
	}
	resize(&b.replica_bounds,len(b.replicas))
	// Placement order already groups copies. Keep it for overlap and pick ties.
	if len(b.replica_bounds) > 0 && len(b.replica_bounds) < 256 {
		for curve, k in b.replicas { b.replica_bounds[k] = Draw_Extent{box=draw_bounds(curve),slot=k} }
		draw_extent_build(b.replica_bounds[:])
	}
	clear(&b.projected)
	clear(&b.strokes)
	b.projected_first = len(b.edges)+len(b.groups)
	b.preloaded = job.load_source != nil
	b.projected_free = b.preloaded && len(b.engrave) > 0
	if b.preloaded && len(b.engrave) > 0 { b.projected_first += len(b.engrave)+1 }
	total := b.projected_first+len(b.groups)+len(b.replicas)
	if b.preloaded && len(b.engrave) > 0 { total += 1 }
	if (b.preloaded || total >= 2048 || len(b.groups) > 0) && total <= 1<<24 {
		resize(&b.projected,total)
		resize(&b.strokes,len(job.originals))
		// Projected quads use the viewport clip constant. Keep a one-based
		// material index in the unused clip field for the live part pose.
		if len(b.replicas) > 0 {
			materials := make(map[int]int,context.temp_allocator)
			for &g,i in b.groups {
				if g.mask != 0 { break }
				materials[g.slot] = i+1
			}
			for pair,i in b.replica_slots {
				b.projected[b.projected_first+len(b.groups)+i].clip_rect.x = f32(materials[pair.y])
			}
		}
	}
	if b.preloaded {
		resize(&b.strokes,len(b.extents))
		b.stroke_origin,b.stroke_zoom,b.all_strokes = -b.projected_origin,max(1,job.load_source.zoom),true
	}
	job.view.zoom,job.view.pan_mm = 1,-b.projected_origin
}

// The worker owns the whole stream until publication. Each group has one
// spare record after its edges so the shared fill encoder can write in place.
// Only the compact tail of fill rectangles and strokes is instanced.
draw_encode_projection :: proc(job: ^Draw_Projection_Job) {
	b,vs := job.baked,&job.view
	vr := Rect{-28,-28,0,0}
	lo,hi := lane_range(len(b.projected) > 0 ? len(b.groups) : 0)
	for i in lo ..< hi {
		g := b.groups[i]
		mask: [2]int
		if g.mask != 0 {
			m := b.groups[g.mask-1]
			mask = {m.first+g.mask-1,m.last+g.mask-1}
		}
		dl := UI_Draw_List{quads=b.projected[:g.last+i+1],count=g.first+i}
		span := draw_encode_fill(vs,&dl,vr,b.edges[g.first:g.last],g.color,mask,true)
		b.projected[b.projected_first+i] = dl.quads[span.y]
		b.projected[b.projected_first+i].clip_rect.x = f32(g.mask != 0 ? g.mask : i+1)
	}
	// Free artwork is drawn above the projected copies. Keep the entire
	// closed set together so nested contours preserve even-odd parity.
	if lane_idx() == 0 && b.preloaded && len(b.engrave) > 0 && len(b.projected) > 0 {
		dl := UI_Draw_List{quads=b.projected[:b.projected_first],count=len(b.edges)+len(b.groups)}
		span := draw_encode_fill(vs,&dl,vr,b.engrave[:],pack_rgba8(176,101,246,98),{},true,true,&b.engrave_proj)
		b.projected[len(b.projected)-1] = dl.quads[span.y]
	}
	first := b.projected_first+len(b.groups)
	for original in ([2]bool{false,true}) {
		if !original && len(b.projected) == 0 { continue }
		dst := original ? b.strokes[:] : b.projected[first:first+len(b.replicas)]
		camera := vs^
		if original && b.preloaded { camera.zoom = b.stroke_zoom }
		rect := original ? b.stroke_rect : vr
		lo,hi = lane_range(len(dst))
		for i in lo ..< hi {
			c: Draw_Curve
			if !original { c = b.replicas[i] }
			else if job.load_source != nil { c = draw_from_item(&job.load_source.items[b.stroke_slots[i]]) }
			else { c = job.originals[i] }
			a,z := vector_mm_to_screen(&camera,rect,c.a),vector_mm_to_screen(&camera,rect,c.b)
			u,v := vector_mm_to_screen(&camera,rect,c.u),vector_mm_to_screen(&camera,rect,c.v)
			color := c.selected ? job.selection_color : arrange_layer_color(c.layer)
			q := draw_curve_quad(rect,c,a,z,u,v,color,camera.zoom)
			if !original {
				q.clip_rect.x = dst[i].clip_rect.x
				q.clip_rect.y = f32(b.replica_slots[i].x+1)
			}
			dst[i] = q
			if original && b.nodes && b.lines_only { dst[i].border_color = u32(c.nodes & 3) }
		}
	}
	lane_sync()
}

Draw_Retained :: struct {
	last_valid,holding_projection: bool,
	projection_queued, projected_free: bool,
	moving_closed: [dynamic]Draw_Curve,
	last_generation: u64,
	pending_source_revision: u64,
	upload: [2]Quad_Upload,
	upload_device: Upload_Device,
	projection: Draw_Projection_Job,
	projection_pose,visible_pose: Cmd_Draw,
	refreshing_pose, project_drag: bool,
	generation: u64,
	awaiting_projection: bool,
	edit_paths: [dynamic]int,
	solve: Draw_Solve,
	ready, selected, moving_fill, moving_art, partitioned, dragging, strokes_only: bool,
	nodes, free_preview: bool,
	refresh_selection: bool,
	point_epoch: u64,
	point_range: [2]int,
	node_slots,highlights,resident_slots: [dynamic]int,
	controls,placements: [dynamic]Draw_Extent,
	snap_others: [dynamic]int,
	edit_slots,node_project: bool,
	node_preview: bool,
	live_scores: [2]int,
	live_commit: u64,
	rigid_fill: bool,
	node_resident: [2]int,
	selection_changed_in_flight: bool,
	extent_index: [dynamic]int,
	stroke_slots: [dynamic]int,
	stroke_blocks: [dynamic]BBox2_f64,
	engrave_slots: [dynamic]int,
	engrave_proj: [dynamic]int,
	lines_only, has_targets, other_selected: bool,
	max_line_span: f64,
	node_mode, fill_count: int,
	part_fills: [dynamic]Draw_Part_Fill,
	moving: [dynamic]bool,
	layer: Proj_Layer,
	revision: u64,
	items: rawptr,
	length, count: int,
	vr: Rect,
	pan: Vec2_f64,
	zoom: f32,
	extents: [dynamic]Draw_Extent,
	slots, dynamic_slots, links, fills: [dynamic]int,
	source_count, quad_count: int,
	groups: [dynamic]Draw_Fill_Group,
	projected: [dynamic]UI_Quad,
	projected_origin: Vec2_f64,
	projected_first: int,
	use_projected, preloaded: bool,
	edges, replicas, engrave: [dynamic]Draw_Curve,
	replica_slots: [dynamic][2]int,
	engrave_bounds: [dynamic]BBox2_f64,
	replica_bounds: [dynamic]Draw_Extent,
	closed: [dynamic]Draw_Curve,
	preview_edges: [dynamic]UI_Quad,
	preview_split: int,
	preview_fixed, preview_bounds: Vec4,
	preview_move_only: bool,
	strokes: [dynamic]UI_Quad,
	stroke_generation: u64,
	stroke_window: BBox2_f64,
	all_strokes: bool,
	stroke_origin: Vec2_f64,
	stroke_zoom: f32,
	stroke_rect: Rect,
	quads: [dynamic]UI_Quad,
}

draw_retained_destroy :: proc(c: ^Draw_Retained) {
	safe_release(&c.upload_device)
	for &u in c.upload { render_drop_upload(&u) }
	if b := c.projection.baked; b != nil { draw_retained_destroy(b); free(b) }
	delete(c.projection.slots)
	delete(c.projection.originals)
	delete(c.projection.view.items)
	proj_pool_destroy(&c.projection.view.proj_pool)
	delete(c.projection.result)
	delete(c.edit_paths)
	delete(c.solve.source)
	delete(c.solve.prepared.clean)
	delete(c.solve.prepared.ordered)
	delete(c.solve.prepared.loops)
	delete(c.solve.prepared.chains)
	delete(c.solve.prepared.region)
	delete(c.solve.prepared.paths)
	delete(c.solve.prepared.ends)
	delete(c.solve.result)
	delete(c.solve.other)
	delete(c.solve.preview)
	delete(c.solve.preview_other)
	delete(c.extents)
	delete(c.extent_index)
	delete(c.node_slots)
	delete(c.highlights)
	delete(c.resident_slots)
	delete(c.controls)
	delete(c.placements)
	delete(c.snap_others)
	delete(c.stroke_slots)
	delete(c.stroke_blocks)
	delete(c.engrave_slots)
	delete(c.engrave_proj)
	delete(c.slots)
	delete(c.part_fills)
	delete(c.moving)
	delete(c.fills)
	delete(c.dynamic_slots)
	delete(c.links)
	delete(c.quads)
	delete(c.closed)
	delete(c.preview_edges)
	delete(c.strokes)
	delete(c.groups)
	delete(c.projected)
	delete(c.edges)
	delete(c.replicas)
	delete(c.replica_slots)
	delete(c.engrave)
	delete(c.moving_closed)
	delete(c.engrave_bounds)
	delete(c.replica_bounds)
	c^ = {}
}

draw_retained_valid :: proc(c: ^Draw_Retained,vs: ^Vector_Space_State) -> bool {
	return c.ready && c.revision == vs.revision && c.items == raw_data(vs.items) && c.length == len(vs.items)
}

draw_extent_build :: proc(a: []Draw_Extent,changed := -1) -> BBox2_f64 {
	m := len(a)/2
	b := a[m].box
	valid := true
	if len(a) <= 16 {
		for &e in a {
			bbox2_expand_point(&b,e.box.min,&valid)
			bbox2_expand_point(&b,e.box.max,&valid)
		}
		a[m].subtree = b
		return b
	}
	for child,i in ([2][]Draw_Extent{a[:m],a[m+1:]}) {
		if len(child) == 0 { continue }
		start := i == 0 ? 0 : m+1
		box := child[len(child)/2].subtree
		if changed < 0 || (changed >= start && changed < start+len(child)) {
			box = draw_extent_build(child,changed < 0 ? -1 : changed-start)
		}
		bbox2_expand_point(&b,box.min,&valid)
		bbox2_expand_point(&b,box.max,&valid)
	}
	a[m].subtree = b
	return b
}

draw_overlaps :: proc(a,b: BBox2_f64) -> bool {
	return a.min.x <= b.max.x && a.max.x >= b.min.x && a.min.y <= b.max.y && a.max.y >= b.min.y
}

// Group nearby records in linear time before building the range tree.
// Imported drawings often alternate between distant regions in file order.
draw_extent_order :: proc(a: []Draw_Extent,blocks: []BBox2_f64 = nil) {
	if len(a) < 256 { return }
	side :: 64
	b := a[0].box
	valid := true
	if len(blocks) > 0 {
		for &block,i in blocks {
			part := a[i*STROKE_BLOCK:min(len(a),(i+1)*STROKE_BLOCK)]
			block = part[0].box
			for &e in part[1:] {
				bbox2_expand_point(&block,e.box.min,&valid)
				bbox2_expand_point(&block,e.box.max,&valid)
			}
			bbox2_expand_point(&b,block.min,&valid)
			bbox2_expand_point(&b,block.max,&valid)
		}
	} else {
		for &e in a { bbox2_expand_point(&b,e.box.min,&valid); bbox2_expand_point(&b,e.box.max,&valid) }
	}
	span := b.max-b.min
	scale := Vec2_f64{side/max(span.x,1e-6),side/max(span.y,1e-6)}
	offsets: [side*side]int
	keys := make([]u16,len(a),context.temp_allocator)
	for &e,i in a {
		p := ((e.box.min+e.box.max)*0.5-b.min)*scale
		key := clamp(int(p.y),0,side-1)*side+clamp(int(p.x),0,side-1)
		keys[i] = u16(key)
		offsets[key] += 1
	}
	n := 0
	for &v in offsets { v,n = n,n+v }
	ordered := make([]Draw_Extent,len(a),context.temp_allocator)
	for key,i in keys {
		ordered[offsets[key]] = a[i]
		offsets[key] += 1
	}
	copy(a,ordered)
}

draw_extent_query :: proc(a: []Draw_Extent,b: BBox2_f64,roots: ^map[int]bool,visible: ^[dynamic]int = nil) {
	if len(a) == 0 { return }
	when ODIN_TEST { local_work.visited += 1 }
	m := len(a)/2
	if !draw_overlaps(a[m].subtree,b) { return }
	batch := a
	if len(a) > 16 {
		draw_extent_query(a[:m],b,roots,visible)
		batch = a[m:m+1]
	}
	for &e in batch {
		if !draw_overlaps(e.box,b) { continue }
		when ODIN_TEST { local_work.candidates += 1 }
		if visible != nil { append(visible,e.slot) }
		else { roots^[e.root] = true }
	}
	if len(a) > 16 { draw_extent_query(a[m+1:],b,roots,visible) }
}

draw_begin_selection :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained) {
	clear(&c.node_slots)
	when ODIN_TEST { local_work.scans += 1 }
	clear(&c.highlights)
	c.lines_only,c.has_targets = true,false
	c.other_selected = false
	c.selected,c.moving_fill,c.count = false,false,0
	c.revision,c.items,c.length = vs.revision,raw_data(vs.items),len(vs.items)
	resize(&c.moving,len(vs.items))
}

draw_track_selection :: #force_inline proc(c: ^Draw_Retained,it: ^Flat_Item,i: int) {
	c.moving[i] = c.dragging && (c.nodes ? it.kind == .Artwork && it.curve.nodes != 0 : it.in_transform)
	if it.kind != .Artwork && it.selected { c.other_selected = true }
	if it.kind != .Artwork { return }
	c.count += 1
	if it.curve.kind != .Line || it.curve.layer == .Engrave || it.curve.warp_output { c.lines_only = false }
	if it.curve.targets != 0 || it.curve.nodes != 0 { c.has_targets = true }
	if it.selected || it.curve.targets != 0 || it.curve.nodes != 0 { append(&c.node_slots,i) }
	if it.selected {
		if !c.selected { c.layer = it.curve.layer }
		c.selected = true
	}
	if c.moving[i] {
		c.moving_art = true
		if it.curve.layer == .Engrave { c.moving_fill = true }
	}
}

draw_update_selection :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained) {
	draw_begin_selection(vs,c)
	for &it,i in vs.items { draw_track_selection(c,&it,i) }
}

STROKE_BLOCK :: 1024 // Even boundaries preserve the shader's adjacent handle pairs.

// Controls have their own point bounds. A single long tangent must not
// inflate every cursor query or change the clipping candidate set.
draw_track_controls :: proc(c: ^Draw_Retained,slot: int,curve: Draw_Curve,refit := false) {
	if curve.kind == .Line || curve.group != 0 || curve.warp_output { return }
	i := 0
	if refit {
		hi := len(c.controls)
		for i < hi {
			m := (i+hi)/2
			if c.controls[m].slot < slot { i = m+1 } else { hi = m }
		}
	}
	for p,k in ([2]Vec2_f64{curve.u,curve.v}) {
		if k == 1 && curve.kind != .Cubic { break }
		if !refit { append(&c.controls,Draw_Extent{slot=slot,box={p,p}}); continue }
		if i >= len(c.controls) || c.controls[i].slot != slot { break }
		c.controls[i].box = {p,p}
		draw_extent_build(c.controls[:],i)
		i += 1
	}
}

draw_retain_sources :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained,profile: ^Profile_Sample = nil,worker := false) {
	if c.extents.allocator.procedure == nil {
		c.node_slots = make([dynamic]int,vs.allocator)
		c.highlights = make([dynamic]int,vs.allocator)
		c.resident_slots = make([dynamic]int,vs.allocator)
		c.controls = make([dynamic]Draw_Extent,vs.allocator)
		c.placements = make([dynamic]Draw_Extent,vs.allocator)
		c.snap_others = make([dynamic]int,vs.allocator)
		c.extent_index = make([dynamic]int,vs.allocator)
		c.stroke_slots = make([dynamic]int,vs.allocator)
		c.stroke_blocks = make([dynamic]BBox2_f64,vs.allocator)
		c.engrave_slots = make([dynamic]int,vs.allocator)
		c.engrave_proj = make([dynamic]int,vs.allocator)
		c.extents = make([dynamic]Draw_Extent,vs.allocator)
		c.slots = make([dynamic]int,vs.allocator)
		c.part_fills = make([dynamic]Draw_Part_Fill,vs.allocator)
		c.moving = make([dynamic]bool,vs.allocator)
		c.fills = make([dynamic]int,vs.allocator)
		c.dynamic_slots = make([dynamic]int,vs.allocator)
		c.links = make([dynamic]int,vs.allocator)
		c.quads = make([dynamic]UI_Quad,UI_INITIAL_QUADS,vs.allocator)
		c.closed = make([dynamic]Draw_Curve,vs.allocator)
		c.preview_edges = make([dynamic]UI_Quad,vs.allocator)
		c.strokes = make([dynamic]UI_Quad,vs.allocator)
		c.groups = make([dynamic]Draw_Fill_Group,vs.allocator)
		c.projected = make([dynamic]UI_Quad,vs.allocator)
		c.edges = make([dynamic]Draw_Curve,vs.allocator)
		c.replicas = make([dynamic]Draw_Curve,vs.allocator)
		c.replica_slots = make([dynamic][2]int,vs.allocator)
		c.engrave = make([dynamic]Draw_Curve,vs.allocator)
		c.moving_closed = make([dynamic]Draw_Curve,vs.allocator)
		c.engrave_bounds = make([dynamic]BBox2_f64,vs.allocator)
		c.replica_bounds = make([dynamic]Draw_Extent,vs.allocator)
	}
	clear(&c.extents)
	c.node_preview = false
	c.stroke_zoom = 0
	c.node_resident = {}
	c.point_epoch = 0
	c.point_range = {}
	clear(&c.slots)
	clear(&c.closed)
	clear(&c.engrave)
	clear(&c.moving_closed)
	clear(&c.engrave_bounds)
	clear(&c.engrave_slots)
	c.partitioned,c.moving_art = false,false
	draw_begin_selection(vs,c)
	resize(&c.links,len(vs.items))
	c.max_line_span = 0
	clear(&c.controls)
	clear(&c.placements)
	clear(&c.snap_others)
	clear(&c.resident_slots)
	c.node_project = false
	c.live_scores,c.live_commit,c.rigid_fill = {},0,false
	// Estimate density from a bounded prefix. Projects often start with a
	// sheet or part even when nearly all remaining items are strokes.
	sample := min(256,len(vs.items))
	if sample > 0 && cap(c.extents) < len(vs.items) {
		art := 0
		for &it in vs.items[:sample] { if it.kind == .Artwork && it.curve.group == 0 { art += 1 } }
		if art*2 >= sample { reserve(&c.extents,len(vs.items)) }
	}
	engrave := make([dynamic]Draw_Curve,context.temp_allocator)
	slots := make([dynamic]int,context.temp_allocator)
	for &it,i in vs.items {
		draw_track_selection(c,&it,i)
		if it.kind == .Part {
			if box,ok := flat_item_world_bbox_mm(vs,&it); ok { append(&c.placements,Draw_Extent{slot=i,box=box}) }
		} else if it.kind != .Artwork || it.curve.group != 0 {
			// Label bounds may allocate a projection. Resolve only on explicit snap.
			append(&c.snap_others,i)
		}
		if !c.moving[i] && it.kind == .Artwork && it.curve.kind != .Line { draw_track_controls(c,i,draw_from_item(&it)) }
		if it.kind != .Artwork || it.curve.group != 0 {
			if it.kind == .Part || it.kind == .Artwork { append(&c.slots,i) }
			continue
		}
		c.links[i] = -1
		if it.curve.layer == .Engrave {
			append(&engrave,draw_from_item(&it))
			append(&slots,i)
		} else if c.moving[i] {
			append(&c.slots,i)
		} else {
			box := BBox2_f64{it.pos_mm,it.pos_mm+it.size_mm}
			if it.rot_deg != 0 { box = draw_bounds(draw_from_item(&it)) }
			span := box.max-box.min
			c.max_line_span = max(c.max_line_span,span.x,span.y)
			append(&c.extents,Draw_Extent{box=box,slot=i,root=i})
		}
	}
	if len(engrave) > 0 {
		ids := path_ids(engrave[:])
		// A node edit changes the closure of the whole connected outline.
		// Keep its unchanged neighbours with it, in their original order.
		if c.moving_fill {
			for id,j in ids { if c.moving[slots[j]] { c.moving[slots[id]] = true } }
			for id,j in ids { c.moving[slots[j]] = c.moving[slots[id]] }
			n := 0
			for j in 0 ..< len(ids) {
				if c.moving[slots[j]] {
					append(&c.slots,slots[j])
					append(&c.moving_closed,engrave[j])
					continue
				}
				engrave[n],slots[n] = engrave[j],slots[j]
				n += 1
			}
			resize(&c.moving_closed,len(draw_closed_edges(c.moving_closed[:])))
			resize(&engrave,n)
			resize(&slots,n)
			ids = path_ids(engrave[:])
		}
		boxes := make([]BBox2_f64,len(ids),context.temp_allocator)
		for curve,j in engrave {
			i,root := slots[j],slots[ids[j]]
			if i != root { c.links[i],c.links[root] = c.links[root],i }
			box := draw_bounds(curve)
			valid := i != root
			bbox2_expand_point(&boxes[ids[j]],box.min,&valid)
			bbox2_expand_point(&boxes[ids[j]],box.max,&valid)
			append(&c.extents,Draw_Extent{box=box,slot=i,root=root})
		}
		contour_start := timer_start()
		closed := draw_closed_edges(engrave[:],ids,slots[:])
		append(&c.engrave_slots,..slots[:len(closed)])
		if profile != nil { profile.contour += timer_elapsed_ms(contour_start) }
		append(&c.engrave,..closed)
		for id in ids[:len(closed)] { append(&c.engrave_bounds,boxes[id]) }
	}
	resize(&c.extent_index,len(vs.items))
	for &i in c.extent_index { i = -1 }
	// Spatial buckets change as items move. Draw in document order, like
	// hit testing, so overlapping strokes keep their order across rebuilds.
	if len(c.controls) > 0 { draw_extent_build(c.controls[:]) }
	if len(c.placements) > 0 {
		draw_extent_order(c.placements[:])
		draw_extent_build(c.placements[:])
	}
	resize(&c.stroke_slots,len(c.extents))
	clear(&c.stroke_blocks)
	// Ungrouped lines are still in painter order here. Retain coarse bounds
	// before the spatial sort so a pan needs no sorting or GPU buffer rewrite.
	if c.lines_only && len(c.extents) >= STROKE_BLOCK*2 {
		resize(&c.stroke_blocks,(len(c.extents)+STROKE_BLOCK-1)/STROKE_BLOCK)
	}
	if len(c.extents) > 0 {
		draw_extent_order(c.extents[:],c.stroke_blocks[:])
		if !worker {
			draw_index_slots(c)
			draw_extent_build(c.extents[:])
		}
	}
	c.ready = true
}

draw_index_slots :: proc(c: ^Draw_Retained) {
	for &e,i in c.extents { c.extent_index[e.slot] = i }
	n := 0
	for index,i in c.extent_index {
		if index >= 0 { c.stroke_slots[n] = i; n += 1 }
	}
}

draw_preview_pose :: proc(app: ^App_State,it: ^Flat_Item) {
	if !it.in_transform { return }
	vs := &app.vector_space
	switch app.vec_transform_mode {
	case .Move: it.pos_mm += app.preview_delta
	case .Rotate: flat_apply_rotation_around_pivot(vs,it,it.pos_mm,it.rot_deg,app.vec_rot_pivot_mm,app.vec_rot_snapped_deg)
	case .Spacing:
		d := (flat_item_world_center_mm(vs,it)-app.vec_rot_pivot_mm)*(app.vec_spacing_scale-1)
		if app.vec_axis_lock == .X { d.y = 0 }
		if app.vec_axis_lock == .Y { d.x = 0 }
		it.pos_mm += d
	}
}

draw_projection_item :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained,app: ^App_State,i: int) -> Flat_Item {
	it := vs.items[i]
	if c.nodes && it.kind == .Artwork && it.curve.nodes != 0 && c.dragging {
		it = draw_item(path_preview(draw_from_item(&it),app.draw.preview),it.id)
	} else if app != nil && !c.nodes { draw_preview_pose(app,&it) }
	// Structural groups are absent from the compact view.
	if it.kind == .Part && it.parent_id != FLAT_ITEM_NONE {
		it.pos_mm,it.rot_deg = flat_item_world_pose(vs,&it)
		it.parent_id = FLAT_ITEM_NONE
	}
	return it
}

draw_projection_inputs :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained,active: []int,app: ^App_State = nil,base := -1,alloc := context.temp_allocator) -> (Vector_Space_State,[]int) {
	// Work on compact frame-local poses. Committed items and the undo snapshot
	// stay untouched while the shader moves the corresponding part outlines.
	view := vs^
	view.items = make([dynamic]Flat_Item,0,len(active),alloc)
	roots := make(map[int]bool,context.temp_allocator)
	for i in active {
		it := draw_projection_item(vs,c,app,i)
		append(&view.items,it)
		if base < 0 && it.kind == .Part && it.part_group_id != 0 && !it.detached {
			if box,ok := flat_item_world_bbox_mm(vs,&it); ok { draw_extent_query(c.extents[:],box,&roots) }
		}
	}
	// The committed tree still contains the original endpoints. Include
	// incoming strokes as well as previous hits, once per source.
	if c.node_preview {
		for i in c.node_slots { roots[i] = true }
	}
	hits := make([dynamic]int,context.temp_allocator)
	for root in roots {
		for i := root; i >= 0; i = c.links[i] { append(&hits,i) }
	}
	slice.sort(hits[:])
	for i in hits {
		it := vs.items[i]
		if c.node_preview && it.curve.nodes != 0 {
			it = draw_item(path_preview(draw_from_item(&it),app.draw.preview),it.id)
		}
		append(&view.items,it)
	}
	return view,hits[:]
}

draw_projection_pose :: proc(app: ^App_State) -> Cmd_Draw {
	if app.draw.tool == .Nodes { return app.draw.preview }
	return {mode=int(app.vec_transform_mode),p=app.vec_rot_pivot_mm,drag=app.preview_delta,
	        angle=app.vec_rot_snapped_deg,scale=app.vec_spacing_scale,axis=app.vec_axis_lock}
}

// Accept progress along a continuous drag, but never advance past the
// pointer after it has reversed. Release and Cancel change the partition.
draw_pose_reversed :: proc(visible,submitted,current: Cmd_Draw) -> bool {
	a,b := submitted.drag-visible.drag,current.drag-submitted.drag
	if a.x*b.x+a.y*b.y < 0 { return true }
	if (submitted.angle-visible.angle)*(current.angle-submitted.angle) < 0 { return true }
	base := visible.scale == 0 ? 1 : visible.scale
	return (submitted.scale-base)*(current.scale-submitted.scale) < 0
}

draw_projection_batch :: proc(app: ^App_State,vr: Rect,slots: []int,cache: ^Draw_Retained = nil,base := -1) {
	if len(slots) == 0 { return }
	vs,c := &app.vector_space,&app.vector_cache.artwork
	strokes := cache == nil && c.strokes_only
	// The worker owns clipped copies. Draw the moving originals at pointer
	// speed, including partial contours the rigid fill shader cannot express.
	interactive := !app.headless && c.count > 0
	if cache == nil && interactive && c.dragging {
		if c.moving_fill && !draw_preview_fill(app,vr) {
			n := len(c.closed)
			append(&c.closed,..c.moving_closed[:])
			_ = draw_fill(app,vr,c.closed[:],pack_rgba8(176,101,246,98))
			resize(&c.closed,n)
		}
		// draw_canvas emits moving node handles and their strokes above the tint.
		if c.nodes { draw_edit_tint(app,vr); return }
		for i in slots {
			if vs.items[i].kind != .Artwork || vs.items[i].curve.group != 0 { continue }
			it := vs.items[i]
			draw_preview_pose(app,&it)
			draw_curve_ui(app,vr,draw_from_item(&it),false,false)
		}
		return
	}
	active := slots
	if base >= 0 {
		// Keep every placement of a family touched by the preview.
		box: BBox2_f64
		valid := false
		for i in slots {
			it := vs.items[i]
			if it.kind != .Artwork { continue }
			if !c.nodes { draw_preview_pose(app,&it) }
			curve := draw_from_item(&it)
			if c.nodes { curve = path_preview(curve,app.draw.preview) }
			b := draw_bounds(curve)
			bbox2_expand_point(&box,b.min,&valid)
			bbox2_expand_point(&box,b.max,&valid)
		}
		hit := make(map[u32]bool,context.temp_allocator)
		for i in slots {
			it := &vs.items[i]
			if it.kind == .Part && it.part_group_id != 0 && !it.detached && draw_overlaps(box,c.part_fills[i].box) {
				hit[it.part_group_id] = true
			}
		}
		active = make([]int,len(slots),context.temp_allocator)
		n := 0
		for i in slots {
			it := &vs.items[i]
			if it.kind == .Artwork || hit[it.part_group_id] { active[n] = i; n += 1 }
		}
		active = active[:n]
	}
	// Free artwork moves independently of the stock. The stationary hit set
	// and compact placement order remain valid throughout this drag.
	reuse := cache != nil && interactive && c.refreshing_pose && c.free_preview &&
	         c.projection.active_count == len(active) && len(active) > 0 && worker_pool_active_job(&app.pool) == .None
	if cache != nil && interactive && worker_pool_active_job(&app.pool) != .None {
		c.projection_queued = true
		return
	}
	view: Vector_Space_State
	hits: []int
	if !reuse { view,hits = draw_projection_inputs(vs,c,active,app,base) }
	pieces: []Path_Piece
	// Snapshot one complete placement set so fills and copies publish together.
	if cache != nil && interactive {
		job := &c.projection
		dispatched := false
		if worker_pool_active_job(&app.pool) == .None {
			// Edits and undo can replace both arrays before the workers finish.
			if job.view.items.allocator.procedure == nil {
				job.view.items = make([dynamic]Flat_Item,app.allocator)
				job.result = make([dynamic]Path_Piece,app.allocator)
				job.slots = make([dynamic]int,app.allocator)
			}
			if job.baked == nil {
				job.originals = make([dynamic]Draw_Curve,app.allocator)
				job.baked = new(Draw_Retained,app.allocator)
				b := job.baked
				b.groups = make([dynamic]Draw_Fill_Group,app.allocator)
				b.projected = make([dynamic]UI_Quad,app.allocator)
				b.strokes = make([dynamic]UI_Quad,app.allocator)
				b.edges = make([dynamic]Draw_Curve,app.allocator)
				b.replicas = make([dynamic]Draw_Curve,app.allocator)
				b.replica_slots = make([dynamic][2]int,app.allocator)
				b.replica_bounds = make([dynamic]Draw_Extent,app.allocator)
				b.part_fills = make([dynamic]Draw_Part_Fill,app.allocator)
				b.moving_closed = make([dynamic]Draw_Curve,app.allocator)
			}
			job.baked.free_preview,job.baked.moving_fill = c.free_preview,c.moving_fill
			job.baked.projected_origin = -vs.pan_mm
			clear(&job.originals)
			if !c.dragging && !c.node_preview && !c.last_valid && len(c.extents) >= UI_INITIAL_QUADS {
				// Never let a worker borrow items that an edit or undo can replace.
				// Keep the same document order as the UI path.
				job.selection_color = ui_theme_color(&app.ui,.Selection_Outline)
				job.baked.stroke_rect = vr
				resize(&job.originals,len(c.extents))
				for slot,k in c.stroke_slots { job.originals[k] = draw_from_item(&vs.items[slot]) }
			}
			if !reuse || len(job.baked.part_fills) != len(c.part_fills) {
				resize(&job.baked.part_fills,len(c.part_fills))
				copy(job.baked.part_fills[:],c.part_fills[:])
			}
			if reuse {
				for i,k in active {
					if c.moving[i] { job.view.items[k] = draw_projection_item(vs,c,app,i) }
				}
			} else {
				job.active_count = len(active)
				clear(&job.slots)
				append(&job.slots,..active)
				append(&job.slots,..hits[:])
				resize(&job.view.items,len(view.items))
				copy(job.view.items[:],view.items[:])
				// Projection IDs and geometry hashes survive selection and pose
				// edits. Keep the worker's private immutable pool across those jobs.
				old,src := &job.view.proj_pool,&view.proj_pool
				same := len(old.ids) == len(src.ids)
				if same {
					for id,i in src.ids {
						if old.ids[i] != id || old.hashes[i] != src.hashes[i] { same = false; break }
					}
				}
				if !same {
					proj_pool_destroy(old)
					old^ = proj_pool_clone(src,app.allocator)
				}
			}
			if worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=draw_project_worker,user_data=job}) {
				job.generation = c.generation
				c.projection_pose = draw_projection_pose(app)
				dispatched = true
			}
		}
		c.awaiting_projection,c.projection_queued = dispatched,!dispatched
		return
	} else {
		pieces = path_project(&view,profile=app.profiler.recording ? &app.profiler.sample : nil,retained=true)
	}
	if !strokes { draw_fills(app,vr,pieces,&view,false,cache,active,base) }
	if c.moving_fill && cache == nil && !draw_preview_fill(app,vr) {
		fill_start := timer_start()
		// Preserve even-odd parity across moving and stationary originals.
		moving := make([dynamic]Draw_Curve,context.temp_allocator)
		for piece in pieces {
			if piece.target < 0 && piece.source < len(active) && piece.curve.layer == .Engrave {
				append(&moving,piece.curve)
			}
		}
		n := len(c.closed)
		contour_start := timer_start()
		append(&c.closed,..draw_closed_edges(moving[:]))
		app.profiler.sample.contour += timer_elapsed_ms(contour_start)
		_ = draw_fill(app,vr,c.closed[:],pack_rgba8(176,101,246,98))
		resize(&c.closed,n)
		app.profiler.sample.fill += timer_elapsed_ms(fill_start)
	}
	if c.nodes && cache == nil { draw_edit_tint(app,vr) }
	for piece in pieces {
		if piece.target < 0 && (c.nodes || piece.source >= len(active)) { continue }
		curve := piece.curve
		if piece.target >= 0 { curve.selected = false }
		if cache != nil {
			append(&cache.replicas,curve)
			source := piece.source
			if source >= len(active) { source = hits[source-len(active)] } else { source = active[source] }
			append(&cache.replica_slots,[2]int{source,active[piece.target]})
			append(&cache.replica_bounds,Draw_Extent{box=draw_bounds(curve),slot=len(cache.replicas)-1})
		} else { draw_curve_ui(app,vr,curve,false,piece.target >= 0) }
	}
	if cache != nil && len(cache.replica_bounds) > 0 { draw_extent_build(cache.replica_bounds[:]) }
}

// Cache a rigid preview once per camera. Other edits keep the last
// complete coverage while the worker resolves the current boundaries.
draw_cache_preview_fill :: proc(app: ^App_State,vr: Rect) {
	c,dl := &app.vector_cache.artwork,&app.ui.draw_list
	clear(&c.preview_edges)
	if !c.free_preview || !c.moving_fill { return }
	art := make([dynamic]Draw_Curve,context.temp_allocator)
	c.preview_move_only = false
	for i in c.dynamic_slots {
		it := &app.vector_space.items[i]
		if it.kind != .Artwork || it.curve.layer != .Engrave { continue }
		if c.nodes {
			mask: u8 = 3
			if it.curve.kind == .Circle { mask = 5 }
			if it.curve.kind == .Circle && it.curve.nodes == 4 { c.preview_move_only = true }
			else if it.curve.nodes & mask != mask { return }
		} else if !it.in_transform { return }
		if !c.rigid_fill { append(&art,draw_from_item(it)) }
	}
	closed := c.moving_closed[:]
	if !c.rigid_fill { closed = draw_closed_edges(art[:]) }
	if len(closed) == 0 { return }
	// The camera scratch stream is empty here. Reuse the normal edge encoder.
	defer { dl.count = 0 }
	fixed := draw_fill(app,vr,c.closed[:],0,retain=true)
	if len(c.closed) > 0 && fixed.y == 0 { return }
	c.preview_split = fixed.y
	if fixed.y > 0 { c.preview_fixed = dl.quads[fixed.y].rect }
	dl.count = fixed.y
	moving := draw_fill(app,vr,closed,0,retain=true)
	if moving.y == 0 { return }
	c.preview_bounds = dl.quads[moving.y].rect
	append(&c.preview_edges,..dl.quads[:moving.y])
}

draw_preview_fill :: proc(app: ^App_State,vr: Rect) -> bool {
	c,dl := &app.vector_cache.artwork,&app.ui.draw_list
	if len(c.preview_edges) == 0 { return false }
	pivot,drag,angle,scale := app.vec_rot_pivot_mm,app.preview_delta,f64(0),f64(1)
	if c.nodes {
		cmd := app.draw.preview
		if cmd.action != .Transform || cmd.align != .None || cmd.axis != .None || cmd.scale <= 0 { return false }
		pivot,drag,angle,scale = cmd.p,cmd.drag,cmd.angle,cmd.scale
		if c.preview_move_only && (angle != 0 || scale != 1) { return false }
	} else if app.vec_transform_mode == .Rotate {
		angle,drag = app.vec_rot_snapped_deg,{}
	} else if app.vec_transform_mode != .Move { return false }
	p := vector_mm_to_screen(&app.vector_space,vr,pivot)
	d := Vec2{f32(drag.x),f32(drag.y)}*c.zoom
	axis := rotate_vec2_cw_deg({1,0},angle)
	x,y := f32(axis.x*scale),f32(axis.y*scale)
	b := c.preview_bounds
	mid := Vec2{b.x+b.z,b.y+b.w}*0.5-p
	half := Vec2{b.z-b.x,b.w-b.y}*0.5
	center := p+d+Vec2{x*mid.x-y*mid.y,y*mid.x+x*mid.y}
	r := Vec2{math.abs(x)*half.x+math.abs(y)*half.y,math.abs(y)*half.x+math.abs(x)*half.y}
	lo,hi := center-r,center+r
	if c.preview_split > 0 {
		f := c.preview_fixed
		lo,hi = {min(lo.x,f.x),min(lo.y,f.y)},{max(hi.x,f.z),max(hi.y,f.w)}
	}
	if hi.x <= vr.x0 || hi.y <= vr.y0 || lo.x >= vr.x1 || lo.y >= vr.y1 { return true }
	first := dl.count
	ui_append_quads(dl,c.preview_edges[:])
	last := dl.count
	x,y = f32(axis.x/scale),f32(-axis.y/scale)
	q := p+d
	ui_push_quad(dl,UI_Quad{flags_border=256,rect={p.x-x*q.x+y*q.y,p.y-y*q.x-x*q.y,x,y}})
	ui_push_quad(dl,UI_Quad{flags_border=640,color=pack_rgba8(176,101,246,98),
		clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},rect={lo.x,lo.y,hi.x,hi.y},
		uv_rect={f32(first),f32(first+c.preview_split),f32(last),0}})
	app.profiler.sample.gpu_fill = true
	if c.rigid_fill { app.profiler.sample.preview_path = "C3   Rigid engraving" }
	return true
}

// Only pixel coordinates change on pan, zoom or resize. Reuse the exact
// millimetre curves to avoid accumulating drift across wheel gestures.
draw_refresh_camera :: proc(app: ^App_State,vr: Rect) {
	vs,c,dl := &app.vector_space,&app.vector_cache.artwork,&app.ui.draw_list
	c.vr,c.pan,c.zoom = vr,vs.pan_mm,vs.zoom
	saved := dl^
	defer { dl^ = saved }
	dl^ = {quads=c.quads[:],storage=&c.quads}
	window := BBox2_f64{vector_screen_to_mm(vs,vr,{vr.x0-6,vr.y0-6}),vector_screen_to_mm(vs,vr,{vr.x1+6,vr.y1+6})}
	// A ring can surround the entire viewport without a single visible edge.
	delta := (vs.pan_mm+c.projected_origin)*f64(vs.zoom)
	c.use_projected = len(c.projected) > 0 && max(math.abs(delta.x),math.abs(delta.y)) < 131072
	clear(&c.closed)
	if !c.preloaded || !c.use_projected {
		for box,i in c.engrave_bounds {
			if draw_overlaps(box,window) { append(&c.closed,c.engrave[i]) }
		}
	}
	draw_cache_preview_fill(app,vr)
	if !c.moving_fill { _ = draw_fill(app,vr,c.closed[:],pack_rgba8(176,101,246,98)) }
	visible := make([dynamic]int,context.temp_allocator)
	if c.preloaded || len(c.extents) >= UI_INITIAL_QUADS {
		// Keep a guard band around the view. Rebase from f64 on large
		// camera changes so repeated zooms never accumulate pixel drift.
		w := c.stroke_window
		outside := window.min.x < w.min.x || window.min.y < w.min.y || window.max.x > w.max.x || window.max.y > w.max.y
		if vs.zoom > 4*c.stroke_zoom || (!c.all_strokes && outside) {
			pad := (window.max-window.min)*0.5
			c.stroke_window = {window.min-pad,window.max+pad}
			c.stroke_rect,c.stroke_origin,c.stroke_zoom = vr,vs.pan_mm,vs.zoom
			c.stroke_generation += 1
			draw_extent_query(c.extents[:],c.stroke_window,nil,&visible)
			c.all_strokes = len(visible) == len(c.extents)
			if c.all_strokes { copy(visible[:],c.stroke_slots[:]) } else { slice.sort(visible[:]) }
			source := dl^
			dl^ = {quads=c.strokes[:],storage=&c.strokes}
			ui_reserve_quads(dl,len(visible))
			for i in visible {
				curve := draw_from_item(&vs.items[i])
				if c.node_preview && curve.nodes != 0 {
					if c.node_resident.y == 0 { continue }
					curve = path_preview(curve,app.draw.preview)
				}
				if c.lines_only {
					col := curve.selected ? ui_theme_color(&app.ui,.Selection_Outline) : arrange_layer_color(curve.layer)
					draw_segment_quad(&app.ui,vr,vector_mm_to_screen(vs,vr,curve.a),vector_mm_to_screen(vs,vr,curve.b),col)
					dl.quads[dl.count-1].border_color = u32(curve.nodes & 3)
				} else { draw_curve_ui(app,vr,curve,controls=false) }
			}
			resize(&c.strokes,dl.count)
			dl^ = source
			clear(&visible)
		}
	} else {
		draw_extent_query(c.extents[:],window,nil,&visible)
		slice.sort(visible[:])
	}
	for i in visible {
		if c.node_preview && vs.items[i].curve.nodes != 0 { continue }
		if app.gpu_preview && c.live_scores.x <= i && i < c.live_scores.y { continue }
		draw_curve_ui(app,vr,draw_from_item(&vs.items[i]),controls=false)
	}
	c.source_count = dl.count
	if c.use_projected {
		clear(&c.fills)
		c.fill_count,c.quad_count = 0,c.source_count
		return
	}
	dl^ = {quads=c.quads[c.source_count:],storage=&c.quads,offset=c.source_count}
	masks := make([][2]int,len(c.groups)+1,context.temp_allocator)
	clear(&c.fills)
	for &g,i in c.groups {
		g.span = {}
		if !draw_overlaps(g.box,window) || (g.mask != 0 && masks[g.mask].y == 0) { continue }
		span := draw_fill(app,vr,c.edges[g.first:g.last],g.color,masks[g.mask])
		g.span = span
		masks[i+1] = span
		if span.y > 0 { append(&c.fills,span.y) }
	}
	c.fill_count = dl.count
	clear(&visible)
	draw_extent_query(c.replica_bounds[:],window,nil,&visible)
	for i in visible { draw_curve_ui(app,vr,c.replicas[i],false,true) }
	c.quad_count = c.source_count+dl.count
}

draw_edit_tint :: proc(app: ^App_State,vr: Rect) {
	if app.draw.tool == .Nodes { app.profiler.sample.filter = app.draw.mode }
	ui_push_quad(&app.ui.draw_list,UI_Quad{rect={vr.x0,vr.y0,vr.x1,vr.y1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=pack_rgba8(9,9,11,152)})
}

// A rebuild owns its inputs. No pointers into live, undoable items cross
// the dispatch boundary. The UI copies a bounded range per frame.
Draw_Rebuild :: struct {
	vs: Vector_Space_State,
	cache: Vector_Cache,
	epoch: u64,
	source: rawptr,
	copied: int,
	dispatched,has_labels: bool,
	pose: Cmd_Draw,
	vr: Rect,
	color: u32,
	elapsed: f64,
}

draw_free_rebuild :: proc(j: ^Draw_Rebuild) {
	alloc := j.vs.allocator
	vector_space_destroy(&j.vs)
	vector_cache_destroy(&j.cache)
	free(j,alloc)
}

draw_release_rebuild :: proc(data: rawptr) {
	if lane_idx() == 0 { draw_free_rebuild(cast(^Draw_Rebuild)data) }
}

draw_rebuild_worker :: proc(data: rawptr) {
	j := cast(^Draw_Rebuild)data
	start := timer_start()
	if lane_idx() == min(1,lane_count()-1) { vector_prepare_pick_blocks(&j.vs,&j.cache) }
	draw_prepare_scene(&j.vs,&j.cache,j.color,j)
	if lane_idx() == 0 {
		render_allocate_scene(&j.cache.artwork)
		j.elapsed = timer_elapsed_ms(start)
	}
}

draw_retire_rebuild :: proc(app: ^App_State) {
	j := app.rebuild
	app.rebuild = nil
	if !worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=draw_release_rebuild,user_data=j}) {
		draw_free_rebuild(j)
	}
}

// A circle is a closed path by itself. Widen the conservative skip intervals
// containing its edge, preserving every other contour and the even-odd order.
draw_patch_ring :: proc(app: ^App_State,k: int,curve: Draw_Curve,box: BBox2_f64) {
	c := &app.vector_cache.artwork
	c.engrave[k],c.engrave_bounds[k] = curve,box
	if !c.preloaded || len(c.projected) == 0 { return }
	view := Vector_Space_State{zoom=1,pan_mm = -c.projected_origin}
	temp: [2]UI_Quad
	dl := UI_Draw_List{quads=temp[:]}
	_ = draw_encode_fill(&view,&dl,{-28,-28,0,0},c.engrave[k:k+1],0,{},true)
	first := c.projected_first-len(c.engrave)-1
	idx := len(c.engrave_proj) == len(c.engrave) ? c.engrave_proj[k] : k
	// A moved edge can leave its sorted band. Keep the refitted interval
	// runs active until the next full encoding restores the band index.
	if len(c.engrave) >= 512 && c.projected[first+1].border_color != 0 {
		c.projected[first+1].border_color = 0
		render_patch_quad(&app.renderer,c,first+1,true)
	}
	edge := &c.projected[first+idx]
	temp[0].color, temp[0].border_color, temp[0].clip_rect.w = edge.color,edge.border_color,edge.clip_rect.w
	edge^ = temp[0]
	for j := idx; ; j = j & (j-1) {
		q := &c.projected[first+j]
		if j+int(q.color>>2) > idx {
			q.border_color = transmute(u32)min(transmute(f32)q.border_color,edge.clip_rect.x)
			q.clip_rect.w = max(q.clip_rect.w,edge.clip_rect.y)
		} else if j != idx {
			if j == 0 { break }
			continue
		}
		render_patch_quad(&app.renderer,c,first+j,true)
		if j == 0 { break }
	}
	last := len(c.projected)-1
	r := &c.projected[last].rect
	b := temp[1].rect
	r^ = {min(r.x,b.x),min(r.y,b.y),max(r.z,b.z),max(r.w,b.w)}
	render_patch_quad(&app.renderer,c,last,true)
}

// The spatial tree keeps its draw order. Refit just the modified leaf and
// its ancestors. A linked placement or a possible topology change needs the
// full projection path instead.
draw_patch_range :: proc(app: ^App_State,pose: [2]int,node_edit := false,slots: []int = nil) -> bool {
	count := slots != nil ? len(slots) : pose.y-pose.x
	if count <= 0 || slots == nil && count > 512 { return false }
	for check in ([2]bool{true,false}) {
		for k in 0 ..< count {
			i := slots != nil ? slots[k] : pose.x+k
			if !draw_patch_pose(app,i,check=check,node_edit=node_edit) { return false }
		}
	}
	c := &app.vector_cache.artwork
	c.revision = app.vector_space.revision
	if c.live_scores.y > 0 && !c.partitioned && count == c.live_scores.y-c.live_scores.x {
		matches := true
		for k in 0 ..< count {
			if (slots != nil ? slots[k] : pose.x+k) != c.live_scores.x+k { matches = false }
		}
		if matches { c.live_commit = c.revision }
	}
	vector_prepare_pick_blocks(&app.vector_space,&app.vector_cache,pose,slots)
	return true
}

draw_stroke_index :: proc(c: ^Draw_Retained,slot: int) -> int {
	lo,hi := 0,len(c.stroke_slots)
	for lo < hi {
		m := (lo+hi)/2
		if c.stroke_slots[m] < slot { lo = m+1 } else { hi = m }
	}
	return lo
}

// An exact one-item history delta can keep the original stroke current
// during a rebuild. It says nothing about masks or spatial bounds, so
// keep their revision unchanged and never use this hint for hit testing.
draw_patch_pending_source :: proc(app: ^App_State,previous: u64,index: int) {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	if index < 0 || index >= len(app.undo_stack) || app.undo_revision != vs.revision ||
	   !c.preloaded || !c.all_strokes || c.dragging || c.refresh_selection || c.nodes ||
	   c.items != raw_data(vs.items) || c.length != len(vs.items) || len(c.strokes) != len(c.stroke_slots) ||
	   previous != c.revision && previous != c.pending_source_revision { return }
	entry := &app.undo_stack[index]
	slot := entry.first
	if !entry.patch || entry.gap != 0 || len(entry.items) != 1 || entry.item_count != c.length || slot >= c.length ||
	   entry.items[0].kind != PACKED_ART || entry.items[0].part_group_id != 0 { return }
	it := &vs.items[slot]
	if it.kind != .Artwork || it.id != entry.items[0].id || it.curve.group != 0 { return }
	i := draw_stroke_index(c,slot)
	if i >= len(c.stroke_slots) || c.stroke_slots[i] != slot { return }
	curve := draw_from_item(it)
	if len(c.stroke_blocks) > 0 {
		box := draw_bounds(curve)
		block := &c.stroke_blocks[i/STROKE_BLOCK]
		valid := true
		bbox2_expand_point(block,box.min,&valid)
		bbox2_expand_point(block,box.max,&valid)
	}
	c.strokes[i].color = it.selected ? ui_theme_color(&app.ui,.Selection_Outline) : arrange_layer_color(curve.layer)
	draw_patch_stroke(app,i,curve)
	c.pending_source_revision = vs.revision
}

draw_patch_stroke :: proc(app: ^App_State,i: int,curve: Draw_Curve) {
	c := &app.vector_cache.artwork
	view := Vector_Space_State{zoom=c.stroke_zoom,pan_mm=c.stroke_origin}
	vr := c.stroke_rect
	q := draw_curve_quad(vr,curve,vector_mm_to_screen(&view,vr,curve.a),vector_mm_to_screen(&view,vr,curve.b),
	                     vector_mm_to_screen(&view,vr,curve.u),vector_mm_to_screen(&view,vr,curve.v),c.strokes[i].color,view.zoom)
	q.border_color = c.lines_only && c.nodes ? u32(curve.nodes & 3) : 0
	q.color = curve.selected ? ui_theme_color(&app.ui,.Selection_Outline) : arrange_layer_color(curve.layer)
	c.strokes[i] = q
	render_patch_quad(&app.renderer,c,i)
	app.profiler.sample.patched += 1
	if app.profiler.invalidation { profile_mark(&app.profiler,draw_bounds(curve),.Selection_Outline) }
}

draw_patch_pose :: proc(app: ^App_State,slot: int,preview := false,check := false,node_edit := false) -> bool {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	if !c.ready || c.dragging || !node_edit && (!c.partitioned || c.refresh_selection || c.awaiting_projection || c.projection_queued) ||
	   app.rebuild != nil || c.revision+u64(!preview) != vs.revision || c.items != raw_data(vs.items) ||
	   c.length != len(vs.items) || len(c.extent_index) != c.length || slot >= c.length { return false }
	it := vs.items[slot]
	local := node_edit && it.curve.layer != .Engrave
	if it.kind != .Artwork || it.curve.group != 0 || (c.nodes && !local && it.curve.kind != .Line) { return false }
	i := c.extent_index[slot]
	if i < 0 || i >= len(c.extents) || c.extents[i].slot != slot { return false }
	stream := c.preloaded || len(c.extents) >= UI_INITIAL_QUADS
	// Partial streams and curve handles have no one-to-one GPU slot.
	// Re-encode the camera window after refitting the existing spatial tree.
	if local && (!c.all_strokes || c.node_preview && c.node_resident.y == 0) { stream = false }
	if stream && (!c.all_strokes || len(c.strokes) != len(c.extents)) { return false }
	if preview {
		masked := c.live_scores.x <= slot && slot < c.live_scores.y
		if (stream || !masked) && vs.zoom > 4*c.stroke_zoom || !c.preloaded && !node_edit && !masked { return false }
		if app.gpu_preview { draw_preview_pose(app,&it) }
	}
	curve := draw_from_item(&it)
	if preview && node_edit { curve = path_preview(curve,app.draw.preview) }
	box := draw_bounds(curve)
	// Only families whose material bounds intersect either pose can gain
	// or lose a projected copy. Let the worker handle those changes.
	if draw_intersects_material(c,box) || draw_intersects_material(c,c.extents[i].box) {
		if !local && !(c.live_scores.x <= slot && slot < c.live_scores.y && curve.layer == .Score) { return false }
		if !check && !preview { c.partitioned = false }
	}
	if curve.layer == .Engrave {
		if curve.kind != .Circle || curve.compound != 0 { return false }
		lo,hi := 0,len(c.engrave_slots)
		for lo < hi {
			m := (lo+hi)/2
			if c.engrave_slots[m] < slot { lo = m+1 } else { hi = m }
		}
		if lo == len(c.engrave_slots) || c.engrave_slots[lo] != slot { return false }
		if !check { draw_patch_ring(app,lo,curve,box) }
	}
	if check { return true }
	if local && !stream { c.stroke_zoom = 0 }
	if !preview { draw_track_controls(c,slot,curve,refit=true) }
	span := box.max-box.min
	c.max_line_span = max(c.max_line_span,span.x,span.y)
	if !preview {
		c.extents[i].box = box
		_ = draw_extent_build(c.extents[:],i)
		app.profiler.sample.refit += 1
		if app.profiler.invalidation { profile_mark(&app.profiler,box,.Diff_Modified) }
	}
	// Even a partial camera window may later reuse the full block bounds.
	if stream || local && len(c.stroke_blocks) > 0 {
		lo := draw_stroke_index(c,slot)
		if lo >= len(c.stroke_slots) || c.stroke_slots[lo] != slot { return false }
		i = lo
		if len(c.stroke_blocks) > 0 {
			valid := true
			b := &c.stroke_blocks[i/STROKE_BLOCK]
			bbox2_expand_point(b,box.min,&valid)
			bbox2_expand_point(b,box.max,&valid)
		}
	}
	if stream { draw_patch_stroke(app,i,curve) }
	if !stream || !c.preloaded && curve.layer == .Engrave || c.preloaded && !c.use_projected { c.zoom = 0 }
	return true
}

// Copy immutable inputs in small bursts. Keep a byte offset, never a pointer
// into a live pool that an intervening command could reallocate.
draw_copy_snapshot :: proc(j: ^Draw_Rebuild,vs: ^Vector_Space_State) -> bool {
	Budget :: struct { start: Timer, skip, copied: int, labels: bool }
	b := Budget{start=timer_start(),skip=j.copied,labels=j.has_labels}
	stage :: proc(b: ^Budget,dst: ^[dynamic]$T,src: [dynamic]T,j: ^Draw_Rebuild) -> bool {
		// A pool can grow between frames even if the item array is unchanged.
		if len(dst^) != 0 && len(dst^) != len(src) { j.epoch += 1; return false }
		if len(src) == 0 { return true }
		if len(dst^) == 0 { dst^ = non_zero_make([dynamic]T,len(src),j.vs.allocator) }
		if b.skip >= len(src)*size_of(T) { b.skip -= len(src)*size_of(T); return true }
		i := b.skip/size_of(T)
		b.skip = 0
		for i < len(src) {
			end := min(len(src),i+(256<<10)/size_of(T))
			copy(dst^[i:end],src[i:end])
			when T == Flat_Item {
				if !b.labels {
					for &it in src[i:end] { if it.kind == .Label { b.labels = true; break } }
				}
			}
			b.copied += (end-i)*size_of(T)
			i = end
			if b.copied >= 4<<20 || timer_elapsed_ms(b.start) >= 1 { return false }
		}
		return true
	}
	defer { j.copied += b.copied; j.has_labels = b.labels }
	return stage(&b,&j.vs.items,vs.items,j) &&
	       stage(&b,&j.vs.proj_pool.ids,vs.proj_pool.ids,j) &&
	       stage(&b,&j.vs.proj_pool.hashes,vs.proj_pool.hashes,j) &&
	       stage(&b,&j.vs.proj_pool.face_ids,vs.proj_pool.face_ids,j) &&
	       stage(&b,&j.vs.proj_pool.bases,vs.proj_pool.bases,j) &&
	       stage(&b,&j.vs.proj_pool.bboxes,vs.proj_pool.bboxes,j) &&
	       stage(&b,&j.vs.proj_pool.loop_start,vs.proj_pool.loop_start,j) &&
	       stage(&b,&j.vs.proj_pool.loop_count,vs.proj_pool.loop_count,j) &&
	       stage(&b,&j.vs.proj_pool.id_to_slot,vs.proj_pool.id_to_slot,j) &&
	       stage(&b,&j.vs.proj_pool.loops,vs.proj_pool.loops,j) &&
	       stage(&b,&j.vs.proj_pool.segs,vs.proj_pool.segs,j) &&
	       stage(&b,&j.vs.proj_pool.pts_x,vs.proj_pool.pts_x,j) &&
	       stage(&b,&j.vs.proj_pool.pts_y,vs.proj_pool.pts_y,j) &&
	       (!b.labels || (stage(&b,&j.vs.str_pool.hashes,vs.str_pool.hashes,j) &&
	       stage(&b,&j.vs.str_pool.offsets,vs.str_pool.offsets,j) &&
	       stage(&b,&j.vs.str_pool.lengths,vs.str_pool.lengths,j) &&
	       stage(&b,&j.vs.str_pool.bytes,vs.str_pool.bytes,j)))
}

draw_large_projection :: proc(vs: ^Vector_Space_State) -> bool {
	return len(vs.proj_pool.segs) >= 4096
}

draw_rebuild_step :: proc(app: ^App_State,vr: Rect) -> bool {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	nodes := app.draw.tool == .Nodes
	j := app.rebuild
	drag := app.gpu_preview || nodes && app.vec_transform_active
	large := draw_large_projection(vs)
	can_wait := app.rebuild_requested && !app.headless && (!app.vec_transform_active || large && drag) &&
	            !app.async_load.in_flight && !app.diff.active && c.last_valid
	if !can_wait { app.rebuild_requested = false }
	// Never inspect worker-owned results until the pool's release store.
	if worker_pool_active_job(&app.pool) != .None { return can_wait }
	if j != nil && (!can_wait || j.epoch != app.rebuild_epoch || j.vs.revision != vs.revision ||
	   drag && j.dispatched && draw_pose_reversed(c.visible_pose,j.pose,draw_projection_pose(app)) ||
	   j.cache.artwork.dragging != drag || drag && j.cache.artwork.nodes != nodes ||
	   j.source != raw_data(vs.items) || len(j.vs.items) != len(vs.items)) {
		draw_retire_rebuild(app)
		return can_wait
	}
	if !can_wait { return false }
	if j == nil {
		j = new(Draw_Rebuild,app.allocator)
		app.rebuild = j
		j.epoch,j.source,j.color = app.rebuild_epoch,raw_data(vs.items),ui_theme_color(&app.ui,.Selection_Outline)
		j.vs = {allocator=app.allocator,revision=vs.revision,pan_mm=vs.pan_mm,zoom=vs.zoom,
		        proj_pool={allocator=app.allocator,next_id=vs.proj_pool.next_id},str_pool={allocator=app.allocator}}
		j.cache.artwork.nodes,j.cache.artwork.node_mode = nodes,app.draw.mode
		j.cache.artwork.dragging = drag
	}
	if !j.dispatched {
		if draw_copy_snapshot(j,vs) {
			j.pose,j.vr = draw_projection_pose(app),vr
			j.vs.pan_mm,j.vs.zoom = vs.pan_mm,vs.zoom
			j.vs.label_cache = make([dynamic]Label_Cache_Entry,app.allocator)
			render_capture_device(&app.renderer,&j.cache.artwork)
			j.dispatched = worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=draw_rebuild_worker,user_data=j})
			if !j.dispatched { draw_free_rebuild(j); app.rebuild = nil }
		}
		return true
	}
	b := &j.cache.artwork
	if !render_stage_scene(&app.renderer,b) { return true }
	b.items = raw_data(vs.items)
	b.generation,b.stroke_generation = c.generation+1,c.stroke_generation+1
	if b.dragging { b.projection.generation,b.projection.elapsed = b.generation,j.elapsed }
	if !drag && c.refresh_selection { b.refresh_selection = true }
	b.solve,c.solve = c.solve,b.solve
	cache := &app.vector_cache
	cache.pick,j.cache.pick = j.cache.pick,cache.pick
	cache.pick_count,cache.pick_revision,cache.pick_items = len(vs.items),vs.revision,b.items
	c^,b^ = b^,c^
	render_publish_scene(&app.renderer,c,b)
	app.profiler.sample.background_projection = j.elapsed
	app.rebuild_requested = false
	draw_retire_rebuild(app)
	return false
}

// Apply the difference between each baked placement and its current pose.
// Keep these transient records out of the held frame so release and cancel
// always resolve against the live document, even before a worker completes.
draw_bind_part_poses :: proc(app: ^App_State,vr: Rect,held: bool) {
	vs,c,dl := &app.vector_space,&app.vector_cache.artwork,&app.ui.draw_list
	dl.part_poses = 0
	if len(dl.projected) == 0 || (!app.gpu_preview && !held) { return }
	start := dl.count
	first := -1
	for &g,i in c.groups {
		if g.mask != 0 { break }
		if g.slot >= len(vs.items) { continue }
		it := vs.items[g.slot]
		if it.kind != .Part || it.id != g.item_id { continue }
		if app.gpu_preview { draw_preview_pose(app,&it) }
		pos,deg := flat_item_world_pose(vs,&it)
		if pos == g.position && deg == g.rotation { continue }
		half := flat_item_local_size_mm(vs,&it)*0.5
		a := vector_mm_to_screen(vs,vr,g.position+half)
		b := vector_mm_to_screen(vs,vr,pos+half)
		axis := rotate_vec2_cw_deg({1,0},deg-g.rotation)
		if first < 0 { first = i }
		for dl.count < start+i-first { ui_push_quad(dl,{flags_border=256}) }
		ui_push_quad(dl,{flags_border=256,rect={a.x,a.y,b.x,b.y},uv_rect={f32(axis.x),f32(axis.y),0,0}})
	}
	if first >= 0 {
		dl.part_poses,dl.part_pose_first,dl.part_pose_count = u32(start+1),u32(first+1),u32(dl.count-start)
	}
}

// Mixed curves have one stationary stroke record. Their handles are
// resolved from the live filter, including controls outside curve bounds.
draw_visible_controls :: proc(app: ^App_State,vr: Rect) {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	if app.draw.mode >= 4 || app.draw.mode == 3 && c.lines_only { return }
	box := BBox2_f64{vector_screen_to_mm(vs,vr,{vr.x0-6,vr.y0-6}),vector_screen_to_mm(vs,vr,{vr.x1+6,vr.y1+6})}
	visible := draw_query_sources(c,box,&app.profiler.sample)
	for i in visible {
		if c.node_preview && vs.items[i].curve.nodes != 0 { continue }
		draw_curve_ui(app,vr,draw_from_item(&vs.items[i]),stroke=false)
	}
}

// During a staged rebuild even the source index can belong to an old
// document revision. Keep the world-space material stream, never the UI.
draw_pending_scene :: proc(app: ^App_State,vr: Rect) {
	vs,c,dl := &app.vector_space,&app.vector_cache.artwork,&app.ui.draw_list
	if len(c.projected) > 0 {
		dl.projected,dl.projected_first,dl.projected_start = c.projected[:],c.projected_first,dl.count
		dl.projected_generation = c.last_generation
		dl.projected_pan = vector_mm_to_screen(vs,vr,c.projected_origin)
		dl.projected_scale,dl.projected_clip = vs.zoom,vr
	} else {
		masks := make([][2]int,len(c.groups)+1,context.temp_allocator)
		for g,i in c.groups {
			if g.mask == 0 || masks[g.mask].y != 0 { masks[i+1] = draw_fill(app,vr,c.edges[g.first:g.last],g.color,masks[g.mask]) }
		}
		for curve in c.replicas { draw_curve_ui(app,vr,curve,false,true) }
	}
	if !c.projected_free || len(c.projected) == 0 {
		n := len(c.closed)
		append(&c.closed,..c.moving_closed[:])
		_ = draw_fill(app,vr,c.closed[:],pack_rgba8(176,101,246,98))
		resize(&c.closed,n)
	}
	nodes := app.draw.tool == .Nodes
	if nodes { draw_edit_tint(app,vr) }
	if nodes && app.ui.box_select.active && app.ui.box_select.in_vector { return }
	if !app.vec_transform_active && !c.dragging && c.all_strokes && !c.refresh_selection && c.node_resident.y == 0 &&
	   c.items == raw_data(vs.items) && c.length == len(vs.items) &&
	   (c.revision == vs.revision || !nodes && c.pending_source_revision == vs.revision) {
		draw_bind_strokes(dl,c,vs,vr,dl.count,nodes && c.lines_only && app.draw.mode <= 2)
		if nodes && !c.lines_only { draw_visible_controls(app,vr) }
		return
	}
	window := BBox2_f64{vector_screen_to_mm(vs,vr,{vr.x0-7,vr.y0-7}),vector_screen_to_mm(vs,vr,{vr.x1+7,vr.y1+7})}
	for &item in vs.items {
		if item.kind != .Artwork || item.curve.group != 0 { continue }
		it := item
		if app.gpu_preview && it.in_transform { draw_preview_pose(app,&it) }
		if it.rot_deg == 0 && (!nodes || it.curve.kind == .Line && it.curve.nodes == 0) &&
		   !draw_overlaps(window,{it.pos_mm,it.pos_mm+it.size_mm}) { continue }
		curve := draw_from_item(&it)
		if nodes && app.vec_transform_active && curve.nodes != 0 {
			draw_curve_ui(app,vr,curve,true,false,{},pack_rgba8(142,155,175,100))
			curve = path_preview(curve,app.draw.preview)
		}
		draw_curve_ui(app,vr,curve)
	}
}

// Experiment C only uses complete, current material streams. If a free
// source can enter or leave a moving part, the normal worker owns the edit.
draw_live_materials :: proc(app: ^App_State) -> bool {
	c,vs := &app.vector_cache.artwork,&app.vector_space
	delta := (vs.pan_mm+c.projected_origin)*f64(vs.zoom)
	return app.profiler.experiment_c && !app.headless && !app.diff.active && !app.rebuild_requested &&
	       app.rebuild == nil && draw_retained_valid(c,vs) && c.last_valid && !c.dragging &&
	       c.partitioned && !c.node_project && !c.awaiting_projection && !c.projection_queued &&
	       c.use_projected && len(c.projected) > 0 && len(c.placements) > 0 &&
	       max(math.abs(delta.x),math.abs(delta.y)) < 131072
}

draw_rigid_parts :: proc(app: ^App_State) -> bool {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	if !app.gpu_preview || c.moving_art || !draw_live_materials(app) { return false }
	n := 0
	for &g in c.groups {
		if g.mask != 0 { break }
		it := vs.items[g.slot]
		if !it.in_transform { continue }
		if it.kind != .Part || it.id != g.item_id || it.parent_id != FLAT_ITEM_NONE { return false }
		draw_preview_pose(app,&it)
		box,ok := flat_item_world_bbox_mm(vs,&it)
		if !ok || draw_extent_hit(c.extents[:],g.box) || draw_extent_hit(c.extents[:],box) { return false }
		n += 1
	}
	return n > 0 && n == app.profiler.gesture.x
}

// A consecutive range permits one exclusion test on the retained copies.
// Build the complete replacement before hiding any source. Each instance
// carries its origin mask and the rigid origin-to-target placement.
draw_live_scores :: proc(app: ^App_State,vr: Rect,span: [2]int,committed: bool) -> ([]UI_Quad,bool) {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	n := len(c.placements)
	if span.x < 0 || span.y <= span.x || span.y > min(len(vs.items),1<<24) ||
	   n == 0 || n > 128 || (span.y-span.x)*n > 512 || len(c.groups) < n { return nil,false }
	for &g in c.groups[:n] {
		if g.mask != 0 || g.slot >= len(vs.items) || g.first >= g.last { return nil,false }
		it := &vs.items[g.slot]
		if it.kind != .Part || it.id != g.item_id { return nil,false }
	}
	out := make([dynamic]UI_Quad,context.temp_allocator)
	for slot in span.x ..< span.y {
		it := vs.items[slot]
		if it.kind != .Artwork || it.curve.layer != .Score || it.curve.group != 0 || it.curve.warp_output { return nil,false }
		if !committed && app.gpu_preview { draw_preview_pose(app,&it) }
		curve := draw_from_item(&it)
		if !committed && app.draw.tool == .Nodes { curve = path_preview(curve,app.draw.preview) }
		box := draw_bounds(curve)
		a,b := vector_mm_to_screen(vs,vr,curve.a),vector_mm_to_screen(vs,vr,curve.b)
		u,v := vector_mm_to_screen(vs,vr,curve.u),vector_mm_to_screen(vs,vr,curve.v)
		q := draw_curve_quad(vr,curve,a,b,u,v,arrange_layer_color(.Score),vs.zoom)
		q.flags_border |= 32768
		for &g,i in c.groups[:n] {
			part := &vs.items[g.slot]
			id := part.part_group_id
			if id == 0 || !draw_match(part,id) || !draw_overlaps(g.box,box) { continue }
			from := vector_mm_to_screen(vs,vr,g.position+flat_item_local_size_mm(vs,part)*0.5)
			for &h in c.groups[:n] {
				target := &vs.items[h.slot]
				if h.slot == g.slot || !draw_match(target,id) ||
				   target.proj_id != part.proj_id && target.source_face_id != part.source_face_id { continue }
				if len(out) >= 256 { return nil,false }
				to := vector_mm_to_screen(vs,vr,h.position+flat_item_local_size_mm(vs,target)*0.5)
				axis := rotate_vec2_cw_deg({1,0},h.rotation-g.rotation)
				pose := UI_Quad{flags_border=256,rect={from.x,from.y,to.x,to.y},
				                uv_rect={f32(axis.x),f32(axis.y),f32(g.first+i),f32(g.last+i)}}
				append(&out,pose,q)
			}
		}
	}
	return out[:],true
}

draw_score_preview :: proc(app: ^App_State,vr: Rect) -> ([2]int,[]UI_Quad) {
	c := &app.vector_cache.artwork
	if !draw_live_materials(app) { return {},nil }
	span: [2]int
	if app.draw.tool == .Nodes && draw_node_preview(app) && len(c.node_slots) > 0 {
		span = {c.node_slots[0],c.node_slots[len(c.node_slots)-1]+1}
		for slot,k in c.node_slots { if slot != span.x+k { return {},nil } }
	} else if app.gpu_preview && app.preview_art_slot > 0 {
		span = {app.preview_art_slot-1,app.preview_art_slot}
	} else { return {},nil }
	quads,ok := draw_live_scores(app,vr,span,false)
	if !ok { return {},nil }
	return span,quads
}

draw_retained_canvas :: proc(app: ^App_State,vr: Rect) -> bool {
	vs,c := &app.vector_space,&app.vector_cache.artwork
	app.ui.draw_list.masked_sources = {}
	// Bulk insertion can invalidate the spatial tree without an undo entry.
	if !app.headless && !app.vec_transform_active && !app.gpu_preview &&
	   len(vs.items) >= UI_INITIAL_QUADS && !draw_retained_valid(c,vs) && c.last_valid {
		app.rebuild_requested = true
	}
	drag := app.gpu_preview || app.draw.tool == .Nodes && app.vec_transform_active
	live: []UI_Quad
	if drag {
		c.live_scores,live = draw_score_preview(app,vr)
		c.live_commit = 0
		if draw_rigid_parts(app) {
			drag = false
			app.profiler.sample.preview_path = "C1   Rigid parts"
		}
	} else if c.live_commit == 0 || c.live_commit != vs.revision || !draw_retained_valid(c,vs) {
		c.live_scores,c.live_commit = {},0
	}
	if app.preview_art_slot != 0 && drag {
		if draw_patch_pose(app,app.preview_art_slot-1,true) {
			drag = false
		} else {
			app.preview_art_slot = 0
			c.live_scores = {}
			c.ready = false
		}
	}
	if !app.headless && draw_large_projection(vs) && c.last_valid &&
	   (!draw_retained_valid(c,vs) || drag != c.dragging && !(drag && app.draw.tool == .Nodes && draw_node_preview(app)) || drag && c.nodes != (app.draw.tool == .Nodes)) {
		app.rebuild_requested = true
	}
	rebuilding := (app.rebuild_requested || app.rebuild != nil) && draw_rebuild_step(app,vr)
	if !rebuilding { draw_build_canvas(app,vr,drag,live) }
	defer draw_bind_part_poses(app,vr,rebuilding || c.holding_projection)
	if rebuilding {
		app.needs_redraw = true
		app.profiler.sample.projection_pending = true
		app.profiler.sample.retained_canvas = true
		draw_pending_scene(app,vr)
		return true
	}
	if !c.awaiting_projection && !c.projection_queued { c.last_valid = !app.headless }
	return false
}

draw_patch_highlights :: proc(app: ^App_State,span: [2]int,exact := false) -> bool {
	c := &app.vector_cache.artwork
	if !c.all_strokes || len(c.strokes) != len(c.stroke_slots) { return false }
	highlight := ui_theme_color(&app.ui,.Selection_Outline)
	changed: [512]int
	n := 0
	for k in 0 ..< (exact ? len(c.highlights) : span.y-span.x) {
		i := exact ? c.highlights[k] : span.x+k
		slot := c.stroke_slots[i]
		it := &app.vector_space.items[slot]
		color := it.selected ? highlight : arrange_layer_color(it.curve.layer)
		bits := c.nodes && c.lines_only ? u32(it.curve.nodes & 3) : 0
		q := &c.strokes[i]
		if q.color == color && q.border_color == bits { continue }
		if n == len(changed) { return false }
		changed[n] = i
		n += 1
		q.color,q.border_color = color,bits
	}
	app.profiler.sample.patched += n
	for i in changed[:n] {
		render_patch_quad(&app.renderer,c,i)
		if app.profiler.invalidation { profile_mark(&app.profiler,c.extents[c.extent_index[c.stroke_slots[i]]].box,.Selection_Outline) }
	}
	return true
}

draw_partition :: proc(vs: ^Vector_Space_State,c: ^Draw_Retained,interactive: bool,rigid := false) -> []int {
	dragging,nodes := c.dragging,c.nodes
	// Moving any instance can change every copy in its component family.
	// Bake all unrelated families once, including their clipped engravings.
	moving := make(map[u32]bool,context.temp_allocator)
	c.free_preview = c.moving_art
	for i in c.slots {
		it := &vs.items[i]
		if c.moving[i] && (it.kind == .Part || it.curve.group != 0) { c.free_preview = false }
		if dragging && it.kind == .Part && it.in_transform && !nodes { moving[it.part_group_id] = true }
	}
	c.strokes_only = c.free_preview && !c.moving_fill
	if c.free_preview {
		resize(&c.part_fills,len(vs.items))
		for i in c.slots {
			c.part_fills[i] = {}
			it := &vs.items[i]
			if it.kind == .Part { c.part_fills[i].box,_ = flat_item_world_bbox_mm(vs,it) }
		}
	}
	clear(&c.dynamic_slots)
	static_slots := make([dynamic]int,context.temp_allocator)
	for i in c.slots {
		it := &vs.items[i]
		// Project moving outlines against parts, reusing stationary masks.
		if c.free_preview {
			if !c.moving[i] { append(&static_slots,i) }
			if c.moving[i] || it.kind == .Part { append(&c.dynamic_slots,i) }
			continue
		}
		group := it.kind == .Artwork ? it.curve.group : it.part_group_id
		if c.moving_art || moving[group] { append(&c.dynamic_slots,i) }
		else { append(&static_slots,i) }
	}
	c.rigid_fill = rigid && c.free_preview && c.moving_fill && !nodes && len(c.placements) == 0 &&
	               len(static_slots) == 0 && len(c.moving_closed) > 0
	if c.rigid_fill {
		for i in c.dynamic_slots {
			it := &vs.items[i]
			if !it.in_transform || it.kind != .Artwork || it.curve.group != 0 { c.rigid_fill = false; break }
		}
	}
	c.project_drag = !c.rigid_fill && dragging && interactive && c.count > 0 &&
	                 (!c.free_preview || c.moving_fill || len(static_slots) > 0)
	if c.project_drag {
		// Include moving families and their stationary neighbours in the
		// same parity calculation. The dynamic pass emits originals only.
		static_slots = c.slots
	}
	if len(static_slots) == 0 || !interactive {
		if len(static_slots) == 0 { draw_keep_materials(c,0) }
		clear(&c.replicas)
		clear(&c.replica_slots)
		clear(&c.replica_bounds)
	}
	return static_slots[:]
}

draw_intersects_material :: proc(c: ^Draw_Retained,box: BBox2_f64) -> bool {
	return len(c.placements) > 0 && draw_extent_hit(c.placements[:],box)
}

draw_extent_hit :: proc(a: []Draw_Extent,box: BBox2_f64) -> bool {
	if len(a) == 0 { return false }
	m := len(a)/2
	if !draw_overlaps(a[m].subtree,box) { return false }
	if len(a) <= 16 {
		for &e in a { if draw_overlaps(e.box,box) { return true } }
		return false
	}
	return draw_overlaps(a[m].box,box) || draw_extent_hit(a[:m],box) || draw_extent_hit(a[m+1:],box)
}

// Only free strokes can move independently of the stored contour groups.
draw_node_preview :: proc(app: ^App_State) -> bool {
	c,vs := &app.vector_cache.artwork,&app.vector_space
	if !c.has_targets || !draw_local_nodes(app) { return false }
	for slot in c.node_slots {
		it := &vs.items[slot]
		if it.curve.layer == .Engrave || it.curve.group != 0 || it.curve.warp_output || c.extent_index[slot] < 0 { return false }
	}
	return true
}

draw_resident_nodes :: proc(app: ^App_State,slots: []int) -> bool {
	c,vs := &app.vector_cache.artwork,&app.vector_space
	if !c.all_strokes || len(c.strokes) != len(c.extents) ||
	   vs.zoom > 4*c.stroke_zoom || !draw_retained_valid(c,vs) { return false }
	for i in slots { if !draw_patch_pose(app,i,preview=true,node_edit=true) { return false } }
	return true
}

draw_build_canvas :: proc(app: ^App_State,vr: Rect,active_drag: bool,live_scores: []UI_Quad) {
	dragging := active_drag
	vs,c := &app.vector_space,&app.vector_cache.artwork
	app.profiler.sample.retained_canvas = true
	nodes := app.draw.tool == .Nodes
	preview := nodes && dragging && draw_node_preview(app)
	if c.nodes != nodes || (nodes && c.node_mode != app.draw.mode) {
		app.profiler.sample.presentation = true
		// Filters only affect the live controls. Keep the spatial partition.
		if c.point_range.y > 0 && c.point_epoch == app.rebuild_epoch { c.refresh_selection = true }
		c.nodes,c.node_mode = nodes,app.draw.mode
	}
	// Keep committed bounds during the gesture. Re-evaluate overlap at
	// each sample, including an edit that first enters a part mid-drag.
	project := false
	if preview { dragging = false }
	if preview && c.live_scores.y == 0 {
		for slot in c.node_slots {
			old := c.extents[c.extent_index[slot]].box
			curve := path_preview(draw_from_item(&vs.items[slot]),app.draw.preview)
			if draw_intersects_material(c,old) || draw_intersects_material(c,draw_bounds(curve)) {
				project = true
				break
			}
		}
	}
	if project != c.node_project { c.partitioned = false }
	c.node_project = project
	if c.node_resident.y > 0 && !preview {
		if !draw_resident_nodes(app,c.resident_slots[:]) { c.zoom,c.stroke_zoom = 0,0 }
		clear(&c.resident_slots)
		c.node_resident = {}
		c.node_preview = false
	}
	if preview && (!c.node_preview || c.node_resident.y > 0) && draw_resident_nodes(app,c.node_slots[:]) {
		if !c.node_preview {
			clear(&c.resident_slots)
			append(&c.resident_slots,..c.node_slots[:])
		}
		c.node_resident = {c.node_slots[0],c.node_slots[len(c.node_slots)-1]+1}
	} else if c.node_preview != preview || c.node_resident.y > 0 {
		c.node_resident = {}
		c.zoom,c.stroke_zoom = 0,0
	}
	c.node_preview = preview
	if c.dragging != dragging {
		c.partitioned = false
		if c.moving_art || nodes { c.ready = false }
		c.dragging = dragging
	}
	if c.refresh_selection && draw_retained_valid(c,vs) && !dragging {
		// Copies and masks are independent of the selection. Only the
		// original stroke colors and node marks can change.
		was_selected := c.selected || c.has_targets
		span := [2]int{0,len(c.stroke_slots)}
		exact := c.point_epoch != 0 && c.point_epoch == app.rebuild_epoch
		if exact {
			span = c.point_range
		} else {
			draw_update_selection(vs,c)
		}
		c.point_range = {}
		c.point_epoch = 0
		if was_selected || c.selected || c.has_targets || span.y > span.x {
			if !draw_patch_highlights(app,span,exact) { c.stroke_zoom,c.zoom = 0,0 }
			c.selection_changed_in_flight = c.awaiting_projection
		}
		clear(&c.highlights)
		c.refresh_selection = false
	}
	if c.refresh_selection || !draw_retained_valid(c,vs) {
		draw_retain_sources(vs,c,&app.profiler.sample)
		app.profiler.sample.reindexed = true
		c.refresh_selection = false
	}
	dl := &app.ui.draw_list
	if !c.partitioned {
		c.preloaded = false
		c.refreshing_pose = false
		c.selection_changed_in_flight = false
		c.generation += 1
		c.awaiting_projection,c.projection_queued = false,false
	} else if (c.awaiting_projection || c.projection_queued) && worker_pool_active_job(&app.pool) == .None {
		// Acquire the completed job before reading its result. A later edit
		// increments generation and can never publish the old placements.
		c.partitioned = false
	}
	job := &c.projection
	published := !c.partitioned && c.awaiting_projection && job.generation == c.generation
	if published && (dragging || project) && draw_pose_reversed(c.visible_pose,c.projection_pose,draw_projection_pose(app)) {
		published,c.awaiting_projection = false,false
		if c.refreshing_pose {
			// Only the pose changed. Keep the complete partition and its GPU
			// generation while the same worker input is updated and resubmitted.
			c.partitioned = true
			draw_projection_batch(app,vr,c.slots[:],c)
		} else { c.generation += 1 }
	}
	if !c.partitioned { c.projection_queued = false }
	if published {
		c.live_scores,c.live_commit = {},0
		c.visible_pose = dragging || project ? c.projection_pose : Cmd_Draw{}
		if c.refreshing_pose || c.generation == app.renderer.projected_generation {
			c.generation += 1
			job.generation = c.generation
			c.refreshing_pose = false
		}
		b := job.baked
		c.groups,b.groups = b.groups,c.groups
		c.projected,b.projected = b.projected,c.projected
		c.projected_first,c.projected_origin = b.projected_first,b.projected_origin
		c.projected_free = b.projected_free
		c.moving_closed,b.moving_closed = b.moving_closed,c.moving_closed
		c.edges,b.edges = b.edges,c.edges
		c.replicas,b.replicas = b.replicas,c.replicas
		c.replica_slots,b.replica_slots = b.replica_slots,c.replica_slots
		c.replica_bounds,b.replica_bounds = b.replica_bounds,c.replica_bounds
		c.part_fills,b.part_fills = b.part_fills,c.part_fills
		app.profiler.sample.background_projection = job.elapsed
		app.profiler.sample.published = true
		c.awaiting_projection = false
		if len(b.strokes) > 0 && !c.selection_changed_in_flight && !c.all_strokes && b.stroke_rect == vr && vs.zoom <= 4 {
			c.strokes,b.strokes = b.strokes,c.strokes
			c.stroke_generation += 1
			c.stroke_origin,c.stroke_rect,c.stroke_zoom = -c.projected_origin,vr,1
			c.all_strokes = true
		}
		c.partitioned = true
	} else if !c.partitioned {
		rigid := app.profiler.experiment_c && app.gpu_preview && app.vec_transform_mode != .Spacing
		static_slots := draw_partition(vs,c,!app.headless,rigid)
		draw_projection_batch(app,vr,static_slots[:],c)
	}
	// Only derived data is held. Recompose originals for the current
	// partition and camera even while the pool is serving an older edit.
	c.holding_projection = (c.awaiting_projection || c.projection_queued) && !c.refreshing_pose && c.last_valid
	if !published && !c.refreshing_pose && !c.partitioned && !c.holding_projection {
		clear(&c.projected)
	}
	// Switching between move and rotate materializes the previous baseline.
	if published || !c.partitioned || c.vr != vr || c.pan != vs.pan_mm || c.zoom != vs.zoom ||
	   (!c.nodes && c.moving_fill && !c.rigid_fill && !app.renderer.vectors_valid) {
		draw_refresh_camera(app,vr)
		c.partitioned = true
	}
	// Coalesce pointer samples while busy. Publish the completed pose first
	// so continuous input cannot starve the display of projected geometry.
	// Bound artwork is rigid in its placement. Only free artwork can
	// change intersections as the placement moves under the pointer.
	if (project || c.project_drag && dragging) && !app.headless && (c.moving_art || len(c.extents) > 0) &&
	   !c.awaiting_projection && !c.projection_queued && len(c.slots) > 0 && c.projection_pose != draw_projection_pose(app) {
		app.needs_redraw = true
		if worker_pool_active_job(&app.pool) == .None {
			c.refreshing_pose = true
			draw_projection_batch(app,vr,c.slots[:],c)
		}
	}
	app.profiler.sample.projection_pending = c.awaiting_projection || c.projection_queued
	if !c.free_preview { draw_projection_batch(app,vr,c.dynamic_slots[:]) }
	start := dl.count
	end := c.source_count+c.fill_count
	if c.use_projected {
		dl.projected,dl.projected_first,dl.projected_start = c.projected[:],c.projected_first,start
		// A preloaded generation carries a final free-fill instance. After
		// repartition the camera stream already contains that coverage.
		if c.projected_free && !c.preloaded { dl.projected = dl.projected[:len(dl.projected)-1] }
		dl.projected_generation = c.holding_projection ? c.last_generation : c.generation
		if !c.holding_projection { c.last_generation = c.generation }
		dl.projected_pan = vector_mm_to_screen(vs,vr,c.projected_origin)
		dl.projected_scale,dl.projected_clip = vs.zoom,vr
	}
	ui_append_quads(dl,c.quads[c.source_count:end])
	// Fill edges and material masks are absolute offsets into the UI stream.
	for i in c.fills {
		if start+i >= dl.count { break }
		q := &dl.quads[start+i]
		q.uv_rect.x += f32(start)
		q.uv_rect.y += f32(start)
		if q.uv_rect.w > 0 { q.uv_rect.z += f32(start); q.uv_rect.w += f32(start) }
	}
	if c.live_scores.y > 0 && c.use_projected {
		quads,ok := live_scores,true
		if c.live_commit != 0 {
			ok = c.holding_projection
			if ok { quads,ok = draw_live_scores(app,vr,c.live_scores,true) }
		}
		if ok {
			dl.masked_sources = {u32(c.live_scores.x+1),u32(c.live_scores.y)}
			ui_append_quads(dl,quads)
			app.profiler.sample.preview_path = "C2   Masked scores"
		}
	}
	if c.nodes && len(c.dynamic_slots) == 0 { draw_edit_tint(app,vr) }
	if !c.nodes { ui_append_quads(dl,c.quads[end:c.quad_count]) }
	if c.free_preview { draw_projection_batch(app,vr,c.dynamic_slots[:],base=start) }
	if c.nodes { ui_append_quads(dl,c.quads[end:c.quad_count]) }
	// The original artwork always draws above component fills and replicas.
	if c.nodes && app.ui.box_select.active && app.ui.box_select.in_vector { return }
	first := dl.count
	ui_append_quads(dl,c.quads[:c.source_count])
	if c.preloaded || len(c.extents) >= UI_INITIAL_QUADS {
		draw_bind_strokes(dl,c,vs,vr,dl.count,c.lines_only && c.nodes && c.node_mode < 3)
	} else if app.gpu_preview && c.live_scores.y > 0 {
		it := vs.items[c.live_scores.x]
		draw_preview_pose(app,&it)
		draw_curve_ui(app,vr,draw_from_item(&it),controls=false)
	}
	for &q in dl.quads[first:dl.count] {
		if q.flags_border == 128 { q.uv_rect.x += f32(first); q.uv_rect.y += f32(first); break }
		if q.flags_border != 256 { break }
	}
	if c.nodes && (!c.lines_only || len(dl.strokes) == 0) {
		draw_visible_controls(app,vr)
	}
}

@(test)
test_auto_select_keys :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	app.ui.has_vector_rect,app.ui.vector_rect = true,{0,0,200,200}
	input := UI_Input{key_count=1,mouse_pos={50,50}}
	input.keys[0].vk,input.keys[0].shift = 'G',true
	app_process_keyboard(&app,input)
	testing.expect(t,app.auto_select_pending && !app.vec_transform_active)
	input.keys[0].vk,input.keys[0].shift = 'S',false
	app_process_keyboard(&app,input)
	vs := &app.vector_space
	testing.expect(t,!app.auto_select_pending && vector_space_selected_count(vs) == 1)
	for it in vs.items { testing.expect(t,it.selected == (it.kind == .Sheet)) }
	input.key_count = 2
	input.keys[0].vk,input.keys[0].shift = 'G',true
	input.keys[1].vk = VK_ESCAPE
	app_process_keyboard(&app,input)
	testing.expect(t,!app.auto_select_pending && vector_space_selected_count(vs) == 1)
	input.keys[1].vk = 'T'
	app_process_keyboard(&app,input)
	testing.expect(t,vector_space_selected_count(vs) == 0 && !app.vec_pattern.active)
}

@(test)
test_drag_free_stroke :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	vs := &app.vector_space
	idx := vector_space_find_by_body(vs,0)
	if idx < 0 { testing.expect(t,false); return }
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[idx].id}))
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={0,110}}))
	pos := vs.items[idx].pos_mm
	vs.pan_mm,vs.zoom = -pos,2
	for i in 0 ..< 1500 {
		a := pos+Vec2_f64{10,10+f64(i)*0.04}
		append(&vs.items,draw_item({a=a,b=a+{12,0},layer=.Score},vs.next_item_id+u32(i)))
	}
	for &it,i in vs.items { it.selected,it.in_transform = i == len(vs.items)-1,i == len(vs.items)-1 }
	app.gpu_preview,app.vec_transform_active,app.vec_transform_mode = true,true,.Move
	ui_begin_frame(&app.ui,UI_Input{viewport_w=1400,viewport_h=800})
	dl := &app.ui.draw_list
	start := timer_start()
	for i in 0 ..< 21 {
		if i == 1 { start = timer_start() }
		app.preview_delta = {300+f64(i),0}
		dl.count = 0
		draw_retained_canvas(&app,{0,0,900,750})
		free_all(context.temp_allocator)
	}
	fmt.printf("Free stroke drag %.3f ms/frame, %d quads\n",timer_elapsed_ms(start)/20,dl.count)
	outside := dl.count
	testing.expect(t,app.vector_cache.artwork.strokes_only)
	testing.expect_value(t,len(app.vector_cache.artwork.dynamic_slots),3)
	app.preview_delta = {}
	dl.count = 0
	draw_retained_canvas(&app,{0,0,900,750})
	testing.expect(t,dl.count > outside)
	app.gpu_preview,app.vec_transform_active = false,false
}

draw_bind_strokes :: proc(dl: ^UI_Draw_List,c: ^Draw_Retained,vs: ^Vector_Space_State,vr: Rect,start: int,anchors: bool) {
	dl.strokes,dl.stroke_start,dl.stroke_generation = c.strokes[:],start,c.stroke_generation
	dl.stroke_anchors = anchors
	// Each endpoint has an opaque 4x4 interior. At this scale every
	// covered line sample lies under at least one of those interiors.
	dl.paired_anchors = anchors && c.max_line_span*f64(vs.zoom) <= 1
	dl.stroke_trim = {}
	if c.all_strokes && vs.zoom >= 0.01 && len(c.stroke_blocks) > 0 && len(c.strokes) == len(c.extents) {
		window := BBox2_f64{vector_screen_to_mm(vs,vr,{vr.x0-8,vr.y0-8}),vector_screen_to_mm(vs,vr,{vr.x1+8,vr.y1+8})}
		lo,hi := 0,len(c.stroke_blocks)
		for lo < hi && !draw_overlaps(c.stroke_blocks[lo],window) { lo += 1 }
		for hi > lo && !draw_overlaps(c.stroke_blocks[hi-1],window) { hi -= 1 }
		dl.stroke_trim = {min(lo*STROKE_BLOCK,len(c.strokes)),max(0,len(c.strokes)-hi*STROKE_BLOCK)}
	}
	dl.stroke_scale = vs.zoom/c.stroke_zoom
	shift := (vs.pan_mm-c.stroke_origin)*f64(vs.zoom)
	dl.stroke_pan = Vec2{f32(shift.x),f32(shift.y)}+Vec2{vr.x0+28,vr.y0+28}-Vec2{c.stroke_rect.x0+28,c.stroke_rect.y0+28}*dl.stroke_scale
	dl.projected_clip = vr
}

@(test)
test_dense_canvas :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	count :: #config(DENSE_ITEMS,79642)
	vs := &app.vector_space
	reserve(&vs.items,len(vs.items)+count)
	for i in 0 ..< count {
		p := Vec2_f64{f64(i%1000),f64(i/1000)}
		append(&vs.items,draw_item({a=p,b=p+{0.8,0.4},layer=.Score},vs.next_item_id+u32(i)))
	}
	vr := Rect{0,0,1200,1100}
	vs.zoom,vs.pan_mm = 1,{}
	ui_begin_frame(&app.ui,UI_Input{viewport_w=1200,viewport_h=1100})
	dl := &app.ui.draw_list
	for pass in 0 ..< 3 {
		start := timer_start()
		frames := pass == 0 ? 1 : 8
		for i in 0 ..< frames {
			if pass == 2 { vs.zoom = 0.99-0.01*f32(i) }
			dl.count = 0
			draw_retained_canvas(&app,vr)
			testing.expect_value(t,dl.count+len(dl.strokes),count)
			free_all(context.temp_allocator)
		}
		fmt.printf("Dense %d pass %d %.3f ms/frame\n",count,pass,timer_elapsed_ms(start)/f64(frames))
	}
	// A control appended after the canvas must survive both CPU and GPU growth.
	dl.chrome_start = dl.count
	ui_push_quad(dl,{rect={0,0,160,24},clip_rect={0,0,1200,1100},color=pack_rgba8(32,200,128,255)})
	testing.expect_value(t,dl.count+len(dl.strokes),count+1)
	if !render_init_headless(&app.renderer,1200,1100,&app.ui.font) { testing.expect(t,false); return }
	params := Render_Scene_Params{ui_draw_list=dl}
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,app.renderer.ui_quad_capacity >= dl.count)
	testing.expect(t,render_save_png(&app.renderer,".build/out/dense.png",""))
	cache := &app.vector_cache.artwork
	if cache.all_strokes {
		generation,zoom,pan := cache.stroke_generation,vs.zoom,vs.pan_mm
		for z in ([4]f32{0.502460,0.244431,0.109426,0.053737}) {
			vs.zoom,vs.pan_mm = z,{11048.8716,7011.0539}
			dl.count = 0
			draw_retained_canvas(&app,vr)
			testing.expect_value(t,cache.stroke_generation,generation)
			testing.expect_value(t,len(dl.strokes),count)
		}
		vs.zoom,vs.pan_mm = zoom,pan
	}
	pick_start := timer_start()
	idx,target := draw_pick(vs,{0.4,0.2},cache)
	testing.expect(t,idx == 0 && target == -1 && len(vs.pieces) == 0)
	fmt.printf("Dense pick %.3f ms\n",timer_elapsed_ms(pick_start))
	for mode in 0 ..< 2 {
		times := make([dynamic]f64,context.temp_allocator)
		misses := 0
		for frame in 0 ..< 24 {
			begin := timer_start()
			generation := cache.stroke_generation
			if mode == 1 && frame == 0 {
				testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
			}
			dl.count,dl.strokes = 0,nil
			vs.zoom = 0.92+0.002*f32(frame)
			draw_retained_canvas(&app,vr)
			if mode == 1 && frame == 0 { fmt.printf("Dense node entry CPU %.3f ms\n",timer_elapsed_ms(begin)) }
			dl.chrome_start = dl.count
			ui_push_quad(dl,{rect={0,0,160,24},clip_rect={0,0,1200,1100},color=pack_rgba8(32,200,128,255)})
			if count >= UI_INITIAL_QUADS {
				testing.expect_value(t,cache.stroke_generation,generation)
				testing.expect_value(t,len(dl.strokes),count)
				testing.expect_value(t,dl.stroke_anchors,mode == 1)
			}
			render_draw_frame(&app.renderer,&params)
			// Drain outside the GPU timestamps so the six query slots can recycle.
			if frame%6 == 5 { testing.expect(t,render_save_png(&app.renderer,".build/out/dense-timing.png","")) }
			r := app.renderer.profile
			if frame >= 6 && r.gpu_frame != 0 {
				append(&times,r.gpu_ms)
				if r.gpu_ms > 1000.0/144 { misses += 1 }
			}
		}
		slice.sort(times[:])
		if mode == 1 {
			start := timer_start()
			snapped := draw_snap(vs,{0.01,0.01},true,cache)
			testing.expect(t,snapped == {} && len(vs.pieces) == 0)
			fmt.printf("Dense edit snap %.3f ms\n",timer_elapsed_ms(start))
			if count >= UI_INITIAL_QUADS {
				press := timer_start()
				testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={},mode=1}))
				fmt.printf("Selection command %.3f ms\n",timer_elapsed_ms(press))
				testing.expect(t,cache.point_epoch == app.rebuild_epoch && cache.point_range == [2]int{0,1})
				testing.expect(t,cache.refresh_selection && draw_retained_valid(cache,vs))
				snap_start := timer_start()
				_ = draw_snap(vs,{0.01,0.01},true,cache)
				testing.expect_value(t,len(vs.pieces),0)
				fmt.printf("First snap after press %.3f ms\n",timer_elapsed_ms(snap_start))
			}
		}
		n := len(times)
		if n > 0 {
			fmt.printf("Dense %d mode %d GPU n=%d median %.3f max %.3f ms over budget %d\n",count,mode,n,times[n/2],times[n-1],misses)
		} else { fmt.println("Dense GPU timestamps unavailable") }
		when count >= 200000 {
			if mode == 1 {
				dl.count,dl.strokes = 0,nil
				start := timer_start()
				draw_retained_canvas(&app,vr)
				elapsed := timer_elapsed_ms(start)
				render_draw_frame(&app.renderer,&params)
				fmt.printf("Selection refresh %.3f ms upload %d bytes\n",elapsed,app.renderer.profile.stroke_bytes)
				testing.expect(t,cache.has_targets && dl.strokes[0].border_color == 1)
			}
			// Pan away, reverse direction, then return. Compare the trimmed
			// submission against the same resident stream with every record.
			pan := vs.pan_mm
			generation := cache.stroke_generation
			for trim in ([2]bool{false,true}) {
				clear(&times)
				peak := 0.0
				for frame in 0 ..< 18 {
					vs.pan_mm.y = -f64(count/1000)*0.8+f64(abs(frame-9))
					dl.count,dl.strokes = 0,nil
					start := timer_start()
					draw_retained_canvas(&app,vr)
					peak = max(peak,timer_elapsed_ms(start))
					if !trim { dl.stroke_trim = {} }
					render_draw_frame(&app.renderer,&params)
					testing.expect_value(t,cache.stroke_generation,generation)
					testing.expect_value(t,app.renderer.profile.stroke_bytes,0)
					if frame%6 == 5 {
						ref := ".build/out/pan-full.png"
						testing.expect(t,render_save_png(&app.renderer,trim ? ".build/out/pan-trim.png" : ref,trim && frame == 17 ? ref : ""))
					}
					r := app.renderer.profile
					if frame >= 6 && r.gpu_frame != 0 { append(&times,r.gpu_ms) }
				}
				if trim { testing.expect(t,dl.stroke_trim.x > 0) }
				slice.sort(times[:])
				if len(times) > 0 {
					fmt.printf("Pan mode %d trim=%v skipped %d CPU peak %.3f GPU n=%d median %.3f max %.3f ms\n",mode,trim,dl.stroke_trim.x,peak,len(times),times[len(times)/2],times[len(times)-1])
				}
			}
			vs.pan_mm.y = 2000
			dl.count,dl.strokes = 0,nil
			draw_retained_canvas(&app,vr)
			testing.expect_value(t,dl.stroke_trim.x,count)
			render_draw_frame(&app.renderer,&params)
			vs.pan_mm = pan
			dl.count,dl.strokes = 0,nil
			draw_retained_canvas(&app,vr)
			testing.expect(t,dl.stroke_trim == {} && cache.stroke_generation == generation)
		}
		free_all(context.temp_allocator)
	}
	when count >= UI_INITIAL_QUADS {
		app.headless = false
		dl.count,dl.strokes = 0,nil
		draw_retained_canvas(&app,vr)
		old := cache.stroke_generation
		// A selected endpoint is intentionally excluded from snapping.
		testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{item_id=vs.items[50].id,pos_mm={-5,-5}}))
		dl.count,dl.strokes = 0,nil
		draw_retained_canvas(&app,vr)
		testing.expect(t,dl.stroke_anchors && len(dl.strokes) == count)
		testing.expect(t,!app.rebuild_requested && cache.nodes && cache.stroke_generation == old)
		testing.expect(t,draw_retained_valid(cache,vs) && draw_snap(vs,{-5.01,-5},true,cache) == Vec2_f64{-5,-5})
		testing.expect_value(t,dl.strokes[0].border_color,u32(vs.items[cache.stroke_slots[0]].curve.nodes & 3))
	}
}

@(test)
test_engraving_gpu :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	if !render_init_headless(&app.renderer,256,192,&app.ui.font) { testing.expect(t,false); return }
	ui_begin_frame(&app.ui,UI_Input{viewport_w=256,viewport_h=192})
	vr := Rect{0,0,256,192}
	vs,dl := &app.vector_space,&app.ui.draw_list
	vs.zoom,vs.pan_mm = 1,{-28,-28}
	// Compare selected and unselected handles with the ordinary UI shader.
	app.draw.tool,app.draw.mode = .Nodes,1
	for i in 0 ..< 93 {
		p := Vec2_f64{10.25+f64(i%10)*23,10.125+f64(i/10)*17}
		delta := i%3 == 0 ? Vec2_f64{0.8,0.4} : i%3 == 1 ? Vec2_f64{0.4,1.1} : Vec2_f64{12.5,6.25}
		draw_curve_ui(&app,vr,{a=p,b=p+delta,nodes=u8(i%4)})
	}
	handles := Render_Scene_Params{ui_draw_list=dl}
	render_draw_frame(&app.renderer,&handles)
	testing.expect(t,render_save_png(&app.renderer,".build/out/handles-reference.png",""))
	dl.strokes,dl.stroke_generation,dl.stroke_scale = dl.quads[:dl.count],1,1
	dl.count = 0
	render_draw_frame(&app.renderer,&handles)
	testing.expect(t,render_save_png(&app.renderer,".build/out/handles.png",".build/out/handles-reference.png"))
	for i in 0 ..< 93 {
		dl.quads[i] = dl.quads[i*3]
		dl.quads[i].border_color = u32(i%4)
	}
	dl.strokes,dl.stroke_generation,dl.stroke_anchors = dl.quads[:93],2,true
	render_draw_frame(&app.renderer,&handles)
	testing.expect(t,render_save_png(&app.renderer,".build/out/handles-instanced.png",".build/out/handles-reference.png"))
	// The compact path must also blend coincident and diagonally adjacent
	// selected/unselected endpoints in exactly the original drawing order.
	for &q,i in dl.strokes {
		if i%4 == 1 { q.uv_rect.xy = dl.strokes[i-1].uv_rect.xy + Vec2{1,1} }
		q.uv_rect.z = q.uv_rect.x + f32(i%3)*0.5
		q.uv_rect.w = q.uv_rect.y + f32(i%5)*0.25
	}
	dl.stroke_generation = 3
	render_draw_frame(&app.renderer,&handles)
	testing.expect(t,render_save_png(&app.renderer,".build/out/pairs-reference.png",""))
	before := make([]u8,256*192*3,context.temp_allocator)
	after := make([]u8,len(before),context.temp_allocator)
	testing.expect(t,render_read_image(&app.renderer,"","",before))
	for compact in ([2]bool{false,true}) {
		dl.projected_clip,dl.paired_anchors = vr,compact
		render_draw_frame(&app.renderer,&handles)
		testing.expect(t,render_read_image(&app.renderer,"","",after))
		// One blended output rounds once instead of rounding after each
		// translucent border. Bound every channel, including overlapping pairs.
		worst := 0
		for v,k in after { worst = max(worst,abs(int(v)-int(before[k]))) }
		testing.expect(t,worst <= 2)
	}
	testing.expect(t,render_save_png(&app.renderer,".build/out/pairs.png",".build/out/pairs-reference.png"))
	dl.paired_anchors = false
	dl.strokes,dl.stroke_anchors,app.draw.tool = nil,false,.Off
	// Same coverage with and without GPU range skips, including a partial
	// final block and overlapping rings that must cancel by even-odd parity.
	rings := make([]Draw_Curve,1027,context.temp_allocator)
	for &ring,k in rings {
		p := Vec2_f64{f64(k%32)*8+4,f64(k/32)*6+2}
		a := p+Vec2_f64{4.25,0}
		ring = {kind=.Circle,a=a,b=a,u=p,v={2*math.PI,0}}
	}
	span := draw_fill(&app,vr,rings,pack_rgba8(176,101,246,98))
	testing.expect(t,span.y == len(rings) && dl.quads[span.x].color>>2 == 1024)
	testing.expect_value(t,dl.quads[span.x+1].border_color,u32(len(rings)))
	for path,mode in ([3]string{".build/out/rings.png",".build/out/rings-interval.png",".build/out/rings-linear.png"}) {
		if mode == 1 { dl.quads[span.x+1].border_color = 0 }
		if mode == 2 {
			for &q in dl.quads[span.x:span.y] { q.color &= 3 }
		}
		scene := Render_Scene_Params{ui_draw_list=dl}
		times: [6]f64
		for k in 0 ..< 12 {
			render_draw_frame(&app.renderer,&scene)
			if k == 5 || k == 11 {
				ref := ".build/out/rings.png"
				testing.expect(t,render_save_png(&app.renderer,path,mode == 0 ? "" : ref))
			}
			if k >= 6 { times[k-6] = app.renderer.profile.gpu_ms }
		}
		slice.sort(times[:])
		fmt.printf("Rings %s GPU median %.3f ms\n",path,times[3])
	}
	dl.count = 0
	for p,i in ([2]Vec2_f64{{120,100},{50,70}}) {
		a := p+Vec2_f64{40,0}
		it := draw_item({kind=.Circle,layer=.Engrave,a=a,b=a,u=p,v={2*math.PI,0}},u32(i+1))
		it.in_transform = i == 1
		append(&vs.items,it)
	}
	app.gpu_preview,app.vec_transform_active = true,true
	for mode in ([2]Vec_Transform_Mode{.Move,.Rotate}) {
		app.vec_transform_mode = mode
		app.preview_delta,app.vec_rot_pivot_mm,app.vec_rot_snapped_deg = {48,16},{80,100},90
		dl.count = 0
		draw_retained_canvas(&app,vr)
		found := false
		for q in dl.quads[:dl.count] { if q.flags_border == 640 { found = true } }
		testing.expect(t,found)
		params := Render_Scene_Params{ui_draw_list=dl}
		render_draw_frame(&app.renderer,&params)
		testing.expect(t,render_save_png(&app.renderer,".build/out/engrave_gpu.png",""))
		dl.count = 0
		moving := vs.items[len(vs.items)-1]
		draw_preview_pose(&app,&moving)
		edges := [2]Draw_Curve{draw_from_item(&vs.items[len(vs.items)-2]),draw_from_item(&moving)}
		_ = draw_fill(&app,vr,edges[:],pack_rgba8(176,101,246,98))
		for edge in edges { draw_curve_ui(&app,vr,edge) }
		render_draw_frame(&app.renderer,&params)
		testing.expect(t,render_save_png(&app.renderer,".build/out/engrave_cpu.png",".build/out/engrave_gpu.png"))
	}
	// A radius edit changes the geometry. A whole-circle node transform
	// can instead use the inverse scale and rotation in the shader.
	app.gpu_preview,app.draw.tool = false,.Nodes
	app.draw.preview = {action=.Transform,p={50,70},scale=1.25,angle=30}
	for mask in ([2]u8{1,5}) {
		vs.items[len(vs.items)-1].curve.nodes = mask
		vs.revision += 1
		dl.count = 0
		app.profiler.sample = {}
		draw_retained_canvas(&app,vr)
		testing.expect_value(t,app.profiler.sample.gpu_fill,mask == 5)
	}
}

@(test)
test_initial_scene :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	vs := &app.vector_space
	n :: #config(INITIAL_ITEMS,32768)
	reserve(&vs.items,len(vs.items)+n)
	for i in 0 ..< n {
		p := Vec2_f64{f64(i%512),f64(i/512)}
		vs.next_item_id += 1
		// Leave the ring interiors visible even at million-line density.
		if p.x < 170 && p.y > 50 && p.y < 145 { p.x += 200 }
		c := Draw_Curve{a=p,b=p+{0.75,0.5},layer=.Score}
		if i >= n-2 {
			center := Vec2_f64{118,104}
			a := center+Vec2_f64{30-f64(i-(n-2))*15,0}
			c = {kind=.Circle,a=a,b=a,u=center,v={2*math.PI,0},layer=.Engrave}
		}
		append(&vs.items,draw_item(c,vs.next_item_id))
	}
	vs.pan_mm,vs.zoom = {},1
	vector_space_recompute_ids(vs)
	path :: ".build/out/initial-scene.plyp"
	testing.expect(t,app_execute_command(&app,Cmd_Save_Project{path=path}))
	app.headless = false
	ui_begin_frame(&app.ui,UI_Input{viewport_w=640,viewport_h=256})
	if !render_init_headless(&app.renderer,640,256,&app.ui.font) { testing.expect(t,false); return }
	vr := Rect{20,10,600,200}
	dl := &app.ui.draw_list
	params := Render_Scene_Params{ui_draw_list=dl}
	draw_retained_canvas(&app,vr)
	render_draw_frame(&app.renderer,&params)
	ref :: ".build/out/initial-reference.png"
	testing.expect(t,render_save_png(&app.renderer,ref,""))
	for pass in 0 ..< 2 {
		last := app.renderer.stroke_generation
		old_index := raw_data(app.vector_cache.artwork.extents)
		start := timer_start()
		testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=path}))
		dispatch := timer_elapsed_ms(start)
		testing.expect(t,app.vector_cache.artwork.ready && raw_data(app.vector_cache.artwork.extents) == old_index)
		worker_pool_wait_idle(&app.pool)
		worker := timer_elapsed_ms(start)-dispatch
		st := &app.async_load
		testing.expect(t,st.result_ok && st.result_cache.artwork.partitioned)
		if !st.result_ok { return }
		testing.expect_value(t,len(st.result_cache.artwork.extents),n)
		batches := 0
		worst := 0.0
		for len(st.result_cache.artwork.strokes)+len(st.result_cache.artwork.projected) > (batches+1)*SCENE_BATCH {
			start = timer_start()
			app_consume_async_load(&app)
			worst = max(worst,timer_elapsed_ms(start))
			testing.expect(t,st.in_flight && app.renderer.stroke_generation == last)
			batches += 1
		}
		start = timer_start()
		app_consume_async_load(&app)
		commit := timer_elapsed_ms(start)
		fmt.printf("Initial upload %d steps max %.3f ms including publication\n",batches+1,max(worst,commit))
		cache := &app.vector_cache
		testing.expect(t,draw_retained_valid(&cache.artwork,vs))
		testing.expect(t,cache.pick_revision == vs.revision && cache.pick_items == raw_data(vs.items))
		testing.expect(t,cache.tree_revision == vs.revision && cache.tree_items == raw_data(vs.items))
		start = timer_start()
		dl.count = 0
		draw_retained_canvas(&app,vr)
		first := timer_elapsed_ms(start)
		testing.expect_value(t,len(dl.strokes),n)
		testing.expect(t,cache.artwork.preloaded && cache.artwork.use_projected && len(dl.projected) > 0)
		testing.expect_value(t,dl.stroke_generation,last+1)
		testing.expect(t,!cache.artwork.awaiting_projection)
		testing.expect(t,len(app.undo_stack) == 1 && len(app.undo_stack[0].items) == len(vs.items))
		testing.expect(t,app.undo_stack[0].items[n] == pack_undo_item(vs,n))
		start = timer_start()
		render_draw_frame(&app.renderer,&params)
		submit := timer_elapsed_ms(start)
		testing.expect(t,render_save_png(&app.renderer,".build/out/initial-prepared.png",ref))
		fmt.printf("Initial %d pass %d dispatch %.3f worker %.3f commit %.3f first canvas %.3f submit %.3f ms\n",n,pass,dispatch,worker,commit,first,submit)
		if pass == 0 { worker_pool_wait_idle(&app.pool) }
		free_all(context.temp_allocator)
	}
	worker_pool_wait_idle(&app.pool)
	ring := &vs.items[len(vs.items)-2]
	testing.expect(t,ring.kind == .Artwork && ring.curve.kind == .Circle)
	id := ring.id
	for pass in 0 ..< 2 {
		start := timer_start()
		testing.expect(t,app_execute_command(&app,Cmd_Set_Flat_Transform{item_id=id,pos_mm={45,60}}))
		command := timer_elapsed_ms(start)
		last := app.renderer.stroke_generation
		worst,worker := 0.0,0.0
		steps := 0
		interrupted := false
		for app.rebuild_requested && steps < 1024 {
			dl.count,dl.strokes,dl.projected = 0,nil,nil
			dl.stroke_generation = 0
			start = timer_start()
			draw_retained_canvas(&app,vr)
			worst = max(worst,timer_elapsed_ms(start))
			steps += 1
			if app.rebuild_requested {
				testing.expect(t,len(dl.strokes) == n && dl.stroke_generation == last && app.renderer.stroke_generation == last)
				if len(dl.strokes) == n {
					curve := draw_from_item(&vs.items[len(vs.items)-2])
					p := vector_mm_to_screen(vs,vr,curve.u)
					actual := dl.strokes[n-2].uv_rect.xy*dl.stroke_scale+dl.stroke_pan
					testing.expect(t,abs(actual.x-p.x) < 0.001 && abs(actual.y-p.y) < 0.001)
				}
				if j := app.rebuild; j != nil && j.dispatched {
					if pass == 1 && !interrupted {
						testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
						interrupted = true
					}
					worker_pool_wait_idle(&app.pool)
					worker = j.elapsed
				}
			}
			worker_pool_wait_idle(&app.pool)
			free_all(context.temp_allocator)
		}
		if pass == 0 {
			testing.expect(t,steps == 0 && len(app.undo_stack[app.undo_cursor].items) == 1)
			dl.count = 0
			draw_retained_canvas(&app,vr)
			testing.expect(t,dl.stroke_generation == last)
		} else {
			testing.expect(t,steps > 1 && steps < 1024 && worker > 0 && interrupted)
			testing.expect(t,dl.stroke_generation == last+1)
		}
		testing.expect(t,draw_retained_valid(&app.vector_cache.artwork,vs))
		testing.expect(t,app.vector_cache.pick_revision == vs.revision)
		render_draw_frame(&app.renderer,&params)
		fmt.printf("Rebuild %d pass %d command %.3f worker %.3f steps %d worst UI %.3f ms\n",n,pass,command,worker,steps,worst)
		if pass == 0 {
			fmt.printf("Sparse edit uploaded %d stroke bytes and %d fill bytes\n",app.renderer.profile.stroke_bytes,app.renderer.profile.projected_bytes)
			testing.expect(t,app.renderer.profile.stroke_bytes == size_of(UI_Quad) && app.renderer.profile.projected_bytes == 2*size_of(UI_Quad))
			testing.expect(t,render_save_png(&app.renderer,".build/out/rebuilt.png",""))
			app.vector_cache.artwork.ready = false
			dl.count,dl.strokes,dl.projected = 0,nil,nil
			draw_retained_canvas(&app,vr)
			render_draw_frame(&app.renderer,&params)
			testing.expect(t,render_save_png(&app.renderer,".build/out/rebuilt-reference.png",".build/out/rebuilt.png"))
			testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
			testing.expect(t,app.undo_synced && app.undo_revision == vs.revision)
			restored_slot := len(vs.items)-2
			testing.expect(t,pack_undo_item(vs,restored_slot) == app_undo_items(&app,app.undo_cursor)[restored_slot])
		} else {
			testing.expect(t,render_save_png(&app.renderer,".build/out/rebuilt-undo.png",ref))
		}
	}
	// Exercise interactive drag, cancellation and commit on the same retained
	// geometry. Rendering a preview must not move the source used for picking.
	slot := len(vs.items)-2
	before := vs.items[slot].pos_mm
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=id}))
	dl.count = 0
	draw_retained_canvas(&app,vr)
	for cancel in ([2]bool{true,false}) {
		app_begin_vector_transform(&app,{100,100})
		testing.expect(t,app.preview_art_slot == slot+1)
		app.preview_delta = {4,6}
		dl.count = 0
		draw_retained_canvas(&app,vr)
		testing.expect(t,vs.items[slot].pos_mm == before && app.preview_art_slot == slot+1)
		if cancel {
			app_cancel_vector_transform(&app)
			testing.expect(t,vs.items[slot].pos_mm == before)
		} else {
			app_confirm_vector_transform(&app)
			testing.expect(t,vs.items[slot].pos_mm == before+Vec2_f64{4,6})
		}
		testing.expect(t,!app.rebuild_requested && draw_retained_valid(&app.vector_cache.artwork,vs))
	}
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={2,3}}))
	testing.expect(t,len(app.undo_stack[app.undo_cursor].items) == 1 && !app.rebuild_requested)
	testing.expect(t,app_undo_items(&app,app.undo_cursor)[slot] == pack_undo_item(vs,slot))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[slot+1].id,additive=true}))
	dl.count = 0
	draw_retained_canvas(&app,vr)
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={-2,-3}}))
	testing.expect(t,!app.rebuild_requested && len(app.undo_stack[app.undo_cursor].items) == 2)
	for entry,i in app_undo_items(&app,app.undo_cursor)[slot:] {
		testing.expect(t,entry == pack_undo_item(vs,slot+i))
	}
}

@(test)
test_engraving_snapshot_budget :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	if !testing.expect(t,app_init(&app,true,1)) { return }
	defer app_destroy(&app)
	vs := &app.vector_space
	for i in 0 ..< 129 { append(&vs.items,draw_item({a={0,0},b={1,0}},u32(i+1))) }
	vs.items[0].kind = .Label
	resize(&vs.str_pool.bytes,16<<20)
	vs.str_pool.bytes[15<<20] = 73
	c := &app.vector_cache.artwork
	c.last_valid,app.headless,app.rebuild_requested = true,false,true
	vr := Rect{0,0,800,600}
	testing.expect(t,draw_rebuild_step(&app,vr))
	if !testing.expect(t,app.rebuild != nil && !app.rebuild.dispatched,"large pools must span frames") { return }
	// Supersede a partially copied snapshot. Only the new bytes may publish.
	vs.revision += 1
	vs.str_pool.bytes[15<<20] = 87
	for _ in 0 ..< 256 {
		worker_pool_wait_idle(&app.pool)
		if app.rebuild != nil && app.rebuild.dispatched {
			testing.expect_value(t,app.rebuild.vs.str_pool.bytes[15<<20],u8(87))
		}
		if !draw_rebuild_step(&app,vr) { break }
	}
	worker_pool_wait_idle(&app.pool)
	testing.expect(t,!app.rebuild_requested && draw_retained_valid(c,vs))
}

@(test)
test_engraving_preview :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	project :: #config(ENGRAVE_PROJECT,"")
	pos := Vec2_f64{}
	when project != "" {
		app.headless = false
		load_start := timer_start()
		testing.expect(t,app_execute_command(&app,Cmd_Load_Project{path=project}))
		worker_pool_wait_idle(&app.pool)
		background := timer_elapsed_ms(load_start)
		commit_start := timer_start()
		app_consume_async_load(&app)
		fmt.printf("Project load %d items worker %.3f commit %.3f ms\n",len(vs.items),background,timer_elapsed_ms(commit_start))
		if len(vs.items) >= 128 && !app.diff.active { testing.expect(t,draw_retained_valid(&app.vector_cache.artwork,vs)) }
		worker_pool_wait_idle(&app.pool)
		app.headless = true
		pos = {-3000,220}
		vs.pan_mm,vs.zoom = {3045.3762,-110.3321},1.847983
	} else {
		testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
		testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
		testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
		idx := vector_space_find_by_body(vs,0)
		if idx < 0 { testing.expect(t,false); return }
		testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[idx].id}))
		testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
		testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={0,110}}))
		pos = vs.items[idx].pos_mm
		vs.pan_mm,vs.zoom = -pos,2
	}
	for &it in vs.items { it.selected,it.in_transform,it.curve.nodes = false,false,0 }
	count := project == "" ? 1500 : max(1,1553-len(vs.items))
	centers := make([dynamic]Vec2_f64,context.temp_allocator)
	when project != "" {
		for &it in vs.items {
			if it.kind == .Part && it.part_group_id != 0 && !it.detached {
				append(&centers,flat_item_world_center_mm(vs,&it))
			}
		}
	}
	for i in 0 ..< count {
		p := pos+Vec2_f64{5+f64(i%50)*2,5+f64(i/50)*2}
		if len(centers) > 0 { p = centers[i%len(centers)]+Vec2_f64{f64(i%17),f64(i%11)} }
		if project != "" && i == count-1 { vs.pan_mm = Vec2_f64{650,350}-p }
		a := p+Vec2_f64{0.75,0}
		append(&vs.items,draw_item({kind=.Circle,a=a,b=a,u=p,v={2*math.PI,0},layer=.Engrave},vs.next_item_id+u32(i)))
	}
	vr := Rect{0,0,900,750}
	when project != "" { vr = {0,0,2560,1440} }
	ui_begin_frame(&app.ui,UI_Input{viewport_w=1400,viewport_h=800})
	app.renderer.initialized = true
	defer { app.renderer.initialized,app.renderer.vectors_valid = false,false }
	last := &vs.items[len(vs.items)-1]
	for nodes in ([2]bool{false,true}) {
		app.draw.tool = nodes ? .Nodes : .Off
		last.selected,last.in_transform,last.curve.nodes = true,!nodes,nodes ? 4 : 0
		when project != "" {
			for &it in vs.items[len(vs.items)-min(count,93):] {
				it.selected,it.in_transform,it.curve.nodes = true,!nodes,nodes ? 4 : 0
			}
		}
		app.gpu_preview,app.vec_transform_active,app.vec_transform_mode = !nodes,true,.Move
		app.vector_cache.artwork.ready,app.renderer.vectors_valid = false,false
		start := timer_start()
		reused := 0
		cold := f64(0)
		for i in 0 ..< 21 {
			if i == 1 {
				cold = timer_elapsed_ms(start)
				s := app.profiler.sample
				fmt.printf("Cold CPU ms: geometry %.3f projection %.3f fill %.3f contours %.3f\n",s.geometry,s.projection,s.fill,s.contour)
				start = timer_start()
			}
			app.profiler.sample = {}
			app.profiler.recording = i == 0
			delta := Vec2_f64{-f64(i)*0.25,0}
			if nodes { app.draw.preview = {action=.Transform,drag=delta,scale=1} }
			else { app.preview_delta = delta }
			app.ui.draw_list.count = 0
			stream := Vector_2D_Draw_List{verts=app_vector_vertices(&app)}
			app_emit_vector_space_geometry(&app,vr,&stream)
			draw_canvas(&app,vr)
			if stream.reuse { reused += 1 }
			app.renderer.vectors_valid = stream.retained
			free_all(context.temp_allocator)
		}
		fmt.printf("Engrave nodes=%v %.3f ms/frame, cold %.3f ms, reuse %d/20, %d quads\n",nodes,timer_elapsed_ms(start)/20,cold,reused,app.ui.draw_list.count)
		testing.expect_value(t,reused,20)
		testing.expect(t,app.vector_cache.artwork.free_preview)
		when project == "" {
			// Compare parity sets with a full projection, ignoring edge order.
			signature :: proc(dl: ^UI_Draw_List,start: int) -> (result: [2][3]u64) {
				for q,j in dl.quads[start:dl.count] {
					if q.flags_border == 640 {
						// Undo the shader's inverse translation for this circle fixture.
						pose := dl.quads[start+j-1].rect
						result[0][0] += 1
						for k in int(q.uv_rect.x) ..< int(q.uv_rect.z) {
							e := dl.quads[k]
							if k >= int(q.uv_rect.y) {
								e.rect -= {pose.x,pose.y,pose.x,pose.y}
								e.uv_rect -= {pose.x,pose.y,0,0}
								e.clip_rect -= {pose.y,pose.y,pose.x,0}
							}
							e.color,e.border_color,e.clip_rect.w = e.color & 3,0,0
							result[0][1] += 1
							result[0][2] += hash_bytes_simd(transmute([]u8)(cast([^]UI_Quad)&e)[:1])
						}
						continue
					}
					if q.flags_border != 128 || q.color != pack_rgba8(176,101,246,98) { continue }
					masked := q.uv_rect.w > 0
					row := &result[masked ? 1 : 0]
					row[0] += 1
					for span in ([2][2]int{{int(q.uv_rect.x),int(q.uv_rect.y)},{int(q.uv_rect.z),int(q.uv_rect.w)}}) {
						if span.y == 0 { continue }
						if span.x < start || span.y >= dl.count { return {} }
						for i in span.x ..< span.y {
							row[1] += 1
							e := dl.quads[i]
							e.color,e.border_color,e.clip_rect.w = e.color & 3,0,0
							row[2] += hash_bytes_simd(transmute([]u8)(cast([^]UI_Quad)&e)[:1])
						}
					}
				}
				return
			}
			dl := &app.ui.draw_list
			for dx in ([3]f64{-2,300,0}) {
				delta := Vec2_f64{dx,0}
				if nodes { app.draw.preview.drag = delta } else { app.preview_delta = delta }
				dl.count = 17
				draw_canvas(&app,vr)
				actual := signature(dl,17)
				testing.expect_value(t,actual[0][0],1)
				testing.expect_value(t,actual[1][0],1)
				dl.count = 17
				if !nodes { last.pos_mm += delta }
				draw_fills(&app,vr,path_project(vs,app.draw.preview))
				if !nodes { last.pos_mm -= delta }
				testing.expect(t,actual == signature(dl,17))
				free_all(context.temp_allocator)
			}
		}
		// Invalidate during a worker run. Only the newest generation may
		// replace the material masks and projected copies.
		cache := &app.vector_cache.artwork
		app.headless = false
		// Capture a complete interactive frame before invalidating the partition.
		app.ui.draw_list.count = 0
		draw_canvas(&app,vr)
		large := draw_large_projection(vs)
		if large { testing.expect(t,cache.last_valid) }
		cache.ready = false
		app.ui.draw_list.count = 0
		start = timer_start()
		draw_canvas(&app,vr)
		first := timer_elapsed_ms(start)
		peak := first
		if large {
			testing.expect(t,app.rebuild_requested && cache.last_valid,"drag must retain the previous generation")
			for _ in 0 ..< 512 {
				if app.rebuild == nil || app.rebuild.dispatched { break }
				app.ui.draw_list.count = 0
				start = timer_start()
				draw_canvas(&app,vr)
				peak = max(peak,timer_elapsed_ms(start))
			}
			testing.expect(t,app.rebuild != nil && app.rebuild.dispatched)
		} else { testing.expect(t,cache.awaiting_projection) }
		previous := cache.generation
		vs.revision += 1
		app.ui.draw_list.count = 0
		draw_canvas(&app,vr)
		if large { testing.expect(t,cache.generation == previous && app.rebuild_requested) }
		else { testing.expect(t,cache.generation != previous && (cache.awaiting_projection || cache.projection_queued)) }
		for _ in 0 ..< 1024 {
			worker_pool_wait_idle(&app.pool)
			app.ui.draw_list.count = 0
			start = timer_start()
			draw_canvas(&app,vr)
			ms := timer_elapsed_ms(start)
			peak = max(peak,ms)
			if !app.rebuild_requested && !cache.awaiting_projection { break }
		}
		testing.expect(t,!app.rebuild_requested && !cache.awaiting_projection && cache.projection.generation == cache.generation)
		testing.expect(t,cache.generation != previous && len(cache.projection.view.items) > 0)
		fmt.printf("Projection setup worst UI %.3f ms\n",peak)
		app.headless = true
		fmt.printf("Projection first UI %.3f ms, worker %.3f ms\n",first,cache.projection.elapsed)
		expected := path_project(&cache.projection.view)
		testing.expect_value(t,len(cache.projection.result),len(expected))
		if len(expected) == len(cache.projection.result) {
			for piece,i in expected { if piece != cache.projection.result[i] { testing.expect(t,false); break } }
		}
		app.headless = false
		worst,misses := f64(0),0
		for frame in 0 ..< 24 {
			delta := Vec2_f64{f64(frame%8)*0.25,0}
			if nodes { app.draw.preview.drag = delta } else { app.preview_delta = delta }
			app.ui.draw_list.count = 0
			begin := timer_start()
			draw_canvas(&app,vr)
			ms := timer_elapsed_ms(begin)
			worst = max(worst,ms)
			if ms > 1000.0/144 { misses += 1 }
			testing.expect(t,!cache.holding_projection)
		}
		fmt.printf("Interactive drag nodes=%v UI n=24 max %.3f ms over budget %d\n",nodes,worst,misses)
		for _ in 0 ..< 2 {
			worker_pool_wait_idle(&app.pool)
			app.ui.draw_list.count = 0
			draw_canvas(&app,vr)
			if !cache.awaiting_projection { break }
		}
		testing.expect(t,!cache.awaiting_projection && cache.projection_pose == draw_projection_pose(&app))
		if large {
			// Recompute the hit set and pose from live items, independently of
			// the compact input reused by the worker on pointer updates.
			view,hits := draw_projection_inputs(vs,cache,cache.slots[:],&app)
			testing.expect_value(t,len(cache.projection.slots),len(cache.slots)+len(hits))
			exact := path_project(&view)
			if testing.expect_value(t,len(cache.projection.result),len(exact)) {
				for piece,i in exact { if piece != cache.projection.result[i] { testing.expect(t,false); break } }
			}
		}
		when project == "" {
			// Use the interactive path. Unrelated replicas must not hide the
			// loss of the specific engraving under the pointer.
			slot := len(vs.items)-1
			for dx in ([3]f64{-2,300,0}) {
				delta := Vec2_f64{dx,0}
				if nodes { app.draw.preview.drag = delta } else { app.preview_delta = delta }
				app.ui.draw_list.count = 0
				draw_canvas(&app,vr)
				testing.expect(t,cache.awaiting_projection && !cache.holding_projection)
				worker_pool_wait_idle(&app.pool)
				app.ui.draw_list.count = 0
				draw_canvas(&app,vr)
				testing.expect(t,!cache.awaiting_projection)
				if !nodes { last.pos_mm += delta }
				exact := path_project(vs,app.draw.preview)
				if !nodes { last.pos_mm -= delta }
				found,want := 0,0
				for pair,k in cache.replica_slots {
					if pair.x != slot { continue }
					found += 1
					match := false
					for piece in exact {
						if piece.source == slot && piece.target == pair.y && piece.curve.a == cache.replicas[k].a &&
						   piece.curve.b == cache.replicas[k].b && piece.curve.u == cache.replicas[k].u { match = true; break }
					}
					testing.expect(t,match)
				}
				for piece in exact { if piece.source == slot && piece.target >= 0 { want += 1 } }
				testing.expect_value(t,found,want)
				testing.expect(t,(found > 0) == (dx != 300))
			}
		}
		app.headless = true
	}
	app.gpu_preview,app.vec_transform_active = false,false
	// Replay the recorded zoom range after publishing a stationary job.
	// The reference uses the same geometry with the CPU camera path.
	app.draw.tool,app.draw.preview = .Off,{}
	for &it in vs.items { it.selected,it.in_transform,it.curve.nodes = false,false,0 }
	zoom_items :: #config(ZOOM_ITEMS,0)
	when zoom_items > 0 {
		reserve(&vs.items,zoom_items)
		for len(vs.items) < zoom_items {
			i := len(vs.items)
			p := Vec2_f64{f64(i%400)*12,f64(i/400)*12}-vs.pan_mm
			append(&vs.items,draw_item({a=p,b=p+{8,4},layer=.Score},vs.next_item_id+u32(i)))
		}
	}
	cache,dl := &app.vector_cache.artwork,&app.ui.draw_list
	cache.ready,app.headless = false,false
	when zoom_items >= UI_INITIAL_QUADS {
		app.renderer.initialized = false
		if !render_init_headless(&app.renderer,u32(vr.x1),u32(vr.y1),&app.ui.font) { testing.expect(t,false); return }
	}
	dl.count = 0
	setup := timer_start()
	draw_canvas(&app,vr)
	dispatch := timer_elapsed_ms(setup)
	pending_generation := cache.generation + u64(app.rebuild_requested)
	when zoom_items >= UI_INITIAL_QUADS { testing.expect(t,app.rebuild_requested) }
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	peak,publish := dispatch,f64(0)
	steps := 0
	for steps < 1024 {
		worker_pool_wait_idle(&app.pool)
		dl.count,dl.projected,dl.strokes = 0,nil,nil
		setup = timer_start()
		draw_canvas(&app,vr)
		publish = timer_elapsed_ms(setup)
		peak = max(peak,publish)
		steps += 1
		if !app.rebuild_requested && !cache.awaiting_projection { break }
	}
	testing.expect(t,steps < 1024)
	worker := app.profiler.sample.background_projection
	fmt.printf("Zoom setup UI %.3f worker %.3f publish %.3f steps %d worst UI %.3f ms\n",dispatch,worker,publish,steps,peak)
	worker_pool_wait_idle(&app.pool)
	testing.expect(t,cache.generation == pending_generation && !cache.awaiting_projection)
	app.headless = true
	testing.expect(t,cache.use_projected && len(dl.projected) > 0)
	if !cache.use_projected { return }
	// Selection must never remove an already visible projection for a frame.
	generation,records := cache.generation,raw_data(dl.projected)
	app.headless = false
	for &it in vs.items {
		if it.kind != .Part { continue }
		for command in ([2]Command{Cmd_Select_Flat{flat_id=it.id},Cmd_Clear_Selection{}}) {
			testing.expect(t,app_execute_command(&app,command))
			dl.count,dl.projected = 0,nil
			draw_canvas(&app,vr)
			testing.expect(t,!cache.awaiting_projection && dl.projected_generation == generation && raw_data(dl.projected) == records)
		}
		break
	}
	app.headless = true
	when zoom_items >= UI_INITIAL_QUADS {
		testing.expect(t,cache.preloaded && app.renderer.stroke_generation == cache.stroke_generation &&
		               app.renderer.projected_generation == cache.generation)
		vs.zoom = 1.096190
		dl.count,dl.projected,dl.strokes = 0,nil,nil
		draw_canvas(&app,vr)
		staged := Render_Scene_Params{ui_draw_list=dl}
		staged_start := timer_start()
		render_draw_frame(&app.renderer,&staged)
		fmt.printf("Initial staged submit %.3f ms\n",timer_elapsed_ms(staged_start))
		testing.expect(t,render_save_png(&app.renderer,".build/out/zoom-staged.png",""))
		// Exercise the unstaged fallback too, as after a device reset.
		render_destroy(&app.renderer)
	}
	app.renderer.initialized = false
	if !render_init_headless(&app.renderer,u32(vr.x1),u32(vr.y1),&app.ui.font) { testing.expect(t,false); return }
	params := Render_Scene_Params{ui_draw_list=dl}
	stream := cache.projected
	// In the recording the window was already presenting before zooming.
	// Measure the first upload separately from device and pipeline startup.
	warm := UI_Draw_List{quads=dl.quads[:1]}
	ui_push_quad(&warm,{rect={0,0,1,1},clip_rect={0,0,1,1},color=0xffffffff})
	warm_scene := Render_Scene_Params{ui_draw_list=&warm}
	render_draw_frame(&app.renderer,&warm_scene)
	testing.expect(t,render_save_png(&app.renderer,".build/out/zoom-warm.png",""))
	for gpu in ([2]bool{true,false}) {
		if !gpu { cache.projected,cache.stroke_zoom = nil,0 }
		worst,total := f64(0),f64(0)
		first_submit,other_submit := f64(0),f64(0)
		base_frame := app.renderer.profile.frame
		uploaded := 0
		for zoom,k in ([6]f32{3.485938,1.096190,0.502460,0.244431,0.109426,0.053737}) {
			vs.zoom = zoom
			dl.count,dl.projected = 0,nil
			start := timer_start()
			draw_canvas(&app,vr)
			ms := timer_elapsed_ms(start)
			worst,total = max(worst,ms),total+ms
			testing.expect(t,(len(dl.projected) > 0) == gpu)
			submit := timer_start()
			render_draw_frame(&app.renderer,&params)
			if k == 0 { first_submit = timer_elapsed_ms(submit) } else { other_submit = max(other_submit,timer_elapsed_ms(submit)) }
			uploaded += app.renderer.profile.ui_bytes+app.renderer.profile.projected_bytes+app.renderer.profile.stroke_bytes
			if gpu {
				testing.expect_value(t,app.renderer.projected_generation,cache.generation)
				testing.expect_value(t,app.renderer.profile.projected_bytes,k == 0 ? len(stream)*size_of(UI_Quad) : 0)
				testing.expect_value(t,app.renderer.profile.projected_instances,len(stream)-cache.projected_first)
				if k > 0 && cache.all_strokes { testing.expect_value(t,app.renderer.profile.stroke_bytes,0) }
			}
			if k == 1 || k == 5 {
				ref := fmt.tprintf(".build/out/zoom-%d.png",k)
				golden := gpu ? "" : ref
				when zoom_items >= UI_INITIAL_QUADS {
					if gpu && k == 1 { golden = ".build/out/zoom-staged.png" }
				}
				testing.expect(t,render_save_png(&app.renderer,gpu ? ref : fmt.tprintf(".build/out/zoom-cpu-%d.png",k),golden))
			}
			free_all(context.temp_allocator)
		}
		// The final PNG readback has drained these six timestamp queries.
		gpu_max := f64(0)
		samples := 0
		for k in 0 ..< 6 {
			render_draw_frame(&app.renderer,&params)
			if app.renderer.profile.gpu_frame == base_frame+u64(k)+1 {
				gpu_max = max(gpu_max,app.renderer.profile.gpu_ms)
				samples += 1
			}
		}
		fmt.printf("Zoom worker stream=%v records=%d CPU mean %.3f max %.3f ms upload %d bytes first submit %.3f later max %.3f GPU n=%d max %.3f ms\n",gpu,len(stream),total/6,worst,uploaded,first_submit,other_submit,samples,gpu_max)
		testing.expect(t,render_save_png(&app.renderer,".build/out/zoom-drain.png",""))
	}
	cache.projected = stream
	// Start a drag, supersede it before publication, then finish the drag.
	// The pending frames must contain the complete previous generation.
	app.headless = false
	// The zoom-out sweep ends with the entire fixture only a few pixels
	// wide. Check continuity at editing scale where individual holes show.
	when project == "" { vs.zoom = 2.5 }
	cache.zoom = 0
	dl.count,dl.strokes,dl.projected = 0,nil,nil
	draw_retained_canvas(&app,vr)
	testing.expect(t,len(dl.projected) > 0 && cache.last_valid)
	render_draw_frame(&app.renderer,&params)
	before :: ".build/out/projection-before.png"
	testing.expect(t,render_save_png(&app.renderer,before,""))
	for nodes in ([2]bool{false,true}) {
		app.draw.tool = nodes ? .Nodes : .Off
		app.gpu_preview,app.vec_transform_active = !nodes,true
		moving := &vs.items[len(vs.items)-1]
		moving.in_transform,moving.curve.nodes = !nodes,nodes ? 1 : 0
		cache.ready = false
		dl.count,dl.strokes,dl.projected = 0,nil,nil
		draw_canvas(&app,vr)
		testing.expect(t,app.rebuild_requested || (cache.awaiting_projection || cache.projection_queued) && cache.holding_projection)
		testing.expect(t,dl.projected_generation == generation && raw_data(dl.projected) == records)
		render_draw_frame(&app.renderer,&params)
		testing.expect(t,render_save_png(&app.renderer,nodes ? ".build/out/projection-nodes.png" : ".build/out/projection-move.png",nodes ? "" : before))
	}
	for _ in 0 ..< 1024 {
		worker_pool_wait_idle(&app.pool)
		dl.count,dl.strokes,dl.projected = 0,nil,nil
		draw_canvas(&app,vr)
		if !app.rebuild_requested && !cache.awaiting_projection && !cache.projection_queued { break }
	}
	testing.expect(t,!app.rebuild_requested && !cache.holding_projection && !cache.awaiting_projection && len(cache.replicas) > 0)
	render_draw_frame(&app.renderer,&params)
	edited :: ".build/out/projection-edit.png"
	testing.expect(t,render_save_png(&app.renderer,edited,".build/out/projection-nodes.png"))
	app.draw.tool,app.vec_transform_active,app.draw.preview = .Off,false,{}
	vs.items[len(vs.items)-1].curve.nodes = 0
	dl.count,dl.strokes,dl.projected = 0,nil,nil
	ui_push_quad(dl,{}) // Simulate an extra widget before the cached fills.
	draw_retained_canvas(&app,vr)
	testing.expect(t,(app.rebuild_requested || cache.holding_projection) && dl.projected_generation != 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/projection-release.png",before))
	for _ in 0 ..< 1024 {
		worker_pool_wait_idle(&app.pool)
		dl.count,dl.strokes,dl.projected = 0,nil,nil
		draw_retained_canvas(&app,vr)
		if !app.rebuild_requested && !cache.awaiting_projection { break }
	}
	testing.expect(t,!app.rebuild_requested && !cache.awaiting_projection && dl.projected_generation != generation && len(dl.projected) > 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/projection-restored.png",before))
}

@(test)
test_projected_fill_generation_sync :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,4,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	testing.expect(t,app_execute_command(&app,Cmd_Select_Part{body_id=0}))
	testing.expect(t,app_execute_command(&app,Cmd_Send_Flat{}))
	app.studio = .Arrange
	vs := &app.vector_space
	idx := vector_space_find_by_body(vs,0)
	if !testing.expect(t,idx >= 0) { return }
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=vs.items[idx].id}))
	testing.expect(t,app_execute_command(&app,Cmd_Duplicate_Selected_Flats{}))
	testing.expect(t,app_execute_command(&app,Cmd_Translate_Selected_Flats{delta_mm={0,110}}))
	for &it in vs.items { it.selected,it.in_transform = false,false }
	pos := vs.items[idx].pos_mm
	for i in 0 ..< 128 {
		p := pos+Vec2_f64{5+f64(i%16)*4,5+f64(i/16)*4}
		append(&vs.items,draw_item({a=p,b=p+{2,1},layer=.Score},vs.next_item_id+u32(i)))
	}
	vs.next_item_id += 128
	vs.revision += 1
	vr := Rect{0,0,512,384}
	vs.zoom,vs.pan_mm = 1.5,-pos+{40,30}
	ui_begin_frame(&app.ui,UI_Input{viewport_w=vr.x1,viewport_h=vr.y1})
	if !render_init_headless(&app.renderer,u32(vr.x1),u32(vr.y1),&app.ui.font) { testing.expect(t,false); return }
	cache,dl := &app.vector_cache.artwork,&app.ui.draw_list
	params := Render_Scene_Params{ui_draw_list=dl}
	app.headless = false
	for _ in 0 ..< 16 {
		worker_pool_wait_idle(&app.pool)
		dl.count,dl.strokes,dl.projected = 0,nil,nil
		draw_canvas(&app,vr)
		if !cache.awaiting_projection { break }
	}
	testing.expect(t,!cache.awaiting_projection && cache.use_projected && len(dl.projected) > 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect_value(t,app.renderer.projected_generation,cache.generation)

	// Pan so the next projection uses a new projected_origin, then trigger an
	// async projection while holding is disabled (e.g. after box select).
	vs.pan_mm += {85,55}
	cache.last_valid = false
	cache.partitioned = false
	dl.count,dl.strokes,dl.projected = 0,nil,nil
	draw_canvas(&app,vr)
	testing.expect(t,cache.awaiting_projection && !cache.holding_projection)
	testing.expect_value(t,len(dl.projected),0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,app.renderer.projected_generation != cache.generation)

	worker_pool_wait_idle(&app.pool)
	dl.count,dl.strokes,dl.projected = 0,nil,nil
	draw_canvas(&app,vr)
	testing.expect(t,!cache.awaiting_projection && cache.use_projected && len(dl.projected) > 0)
	render_draw_frame(&app.renderer,&params)
	testing.expect_value(t,app.renderer.projected_generation,cache.generation)
	testing.expect(t,app.renderer.profile.projected_bytes > 0)
	gpu_png :: ".build/out/fill-sync-gpu.png"
	testing.expect(t,render_save_png(&app.renderer,gpu_png,""))

	// Compare against an unprojected reference at the exact same camera.
	saved_proj := cache.projected
	cache.projected = nil
	cache.zoom = 0
	dl.count,dl.strokes,dl.projected = 0,nil,nil
	draw_canvas(&app,vr)
	testing.expect_value(t,len(dl.projected),0)
	render_draw_frame(&app.renderer,&params)
	testing.expect(t,render_save_png(&app.renderer,".build/out/fill-sync-ref.png",gpu_png))
	cache.projected = saved_proj
	cache.zoom = 0
	dl.count,dl.strokes,dl.projected = 0,nil,nil
	draw_canvas(&app,vr)
	render_draw_frame(&app.renderer,&params)

	// Confirm a part move while cache.dragging is false; fills must re-project.
	part_slot := -1
	for &it,i in vs.items {
		if it.kind == .Part { part_slot = i; break }
	}
	testing.expect(t,part_slot >= 0)
	if part_slot >= 0 {
		vs.items[part_slot].selected = true
		vs.items[part_slot].in_transform = true
		vs.items[part_slot].sub_origin_mm = vs.items[part_slot].pos_mm
		app.vec_transform_active = true
		app.gpu_preview = true
		app.preview_delta = {35,25}
		testing.expect(t,!cache.dragging)
		app_confirm_vector_transform(&app)
		testing.expect(t,!cache.partitioned)
		for _ in 0 ..< 64 {
			worker_pool_wait_idle(&app.pool)
			dl.count,dl.strokes,dl.projected = 0,nil,nil
			draw_canvas(&app,vr)
			if !app.rebuild_requested && !cache.awaiting_projection { break }
		}
		testing.expect(t,!app.rebuild_requested && !cache.awaiting_projection && cache.use_projected && len(dl.projected) > 0)
		render_draw_frame(&app.renderer,&params)
		testing.expect_value(t,app.renderer.projected_generation,cache.generation)
		confirm_png :: ".build/out/fill-confirm-gpu.png"
		testing.expect(t,render_save_png(&app.renderer,confirm_png,""))

		saved_proj = cache.projected
		cache.projected = nil
		cache.zoom = 0
		dl.count,dl.strokes,dl.projected = 0,nil,nil
		draw_canvas(&app,vr)
		render_draw_frame(&app.renderer,&params)
		testing.expect(t,render_save_png(&app.renderer,".build/out/fill-confirm-ref.png",confirm_png))
		cache.projected = saved_proj
	}
}

draw_finish_solve :: proc(app: ^App_State) {
	s := &app.draw
	job := &app.vector_cache.artwork.solve
	if worker_pool_active_job(&app.pool) != .None && app.pool.job.user_data == job && s.tool != job.tool {
		intrinsics.atomic_store_explicit(&job.cancel,true,.Relaxed)
	}
	if s.pending && worker_pool_active_job(&app.pool) == .None {
		app_push_command(app,Cmd_Draw{action=.Point,tool=s.tool,p=s.pending_point,free=true})
	}
}

draw_direction_guides :: proc(app: ^App_State,vr: Rect,origin: Vec2_f64) {
	center := vector_mm_to_screen(&app.vector_space,vr,origin)
	col := ui_apply_alpha(ui_theme_color(&app.ui,.Selection_Outline),0.65)
	draw_segment_quad(&app.ui,vr,{center.x,vr.y0},{center.x,vr.y1},col)
	for slope in ([3]f32{-1,0,1}) {
		draw_segment_quad(&app.ui,vr,{vr.x0,center.y+(vr.x0-center.x)*slope},{vr.x1,center.y+(vr.x1-center.x)*slope},col)
	}
}

draw_canvas :: proc(app: ^App_State,vr: Rect) {
	vs,s := &app.vector_space,&app.draw
	defer { if app.profiler.invalidation || app.profiler.freshness { profile_overlay(app,vr) } }
	if app.vec_transform_active && app.vec_transform_mode == .Move && app.ui.input.shift &&
	   app.vec_axis_lock == .None && app.vec_snap.stage == .Off {
		draw_direction_guides(app,vr,app.vec_transform_start_mm)
	}
	draw_finish_solve(app)
	warp_moving := vs.warp.owner != 0 && (s.preview.action == .Transform || app.warp_job != nil && (!app.warp_job.preview || app.warp_job.pending))
	if warp_moving { warp_canvas(app,vr); return }
	defer {
		if vs.warp_group_count != 0 && (s.tool == .Nodes || vs.warp_suspended_count > 0) { warp_draw_lattices(app,vr) }
	}
	live := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active || app.inspector_edit.previewing
	fixed_align := app.vec_align.active || app.vec_rot_align.active
	if s.tool == .Off && (app.gpu_preview || ((fixed_align || (!live && (!app.headless || len(vs.items) >= 128))) && app.renderer.initialized && !app.diff.active)) {
		draw_retained_canvas(app,vr)
		return
	}
	pieces: []Path_Piece
	node_cache := s.tool == .Nodes && (!app.headless || len(vs.items) >= 128) && app.renderer.initialized && !app.diff.active &&
	              !app.vec_align.active && !app.vec_pattern.active && !app.inspector_edit.previewing
	staged := false
	if node_cache {
		staged = draw_retained_canvas(app,vr)
	} else {
		profile := app.profiler.recording ? &app.profiler.sample : nil
		if live { pieces = path_project(vs,s.preview,profile=profile) } else { pieces = path_display(vs,profile) }
		draw_fills(app,vr,pieces)
	}
	if pat := &app.vec_pattern; pat.active && vector_space_count_kind(vs,.Artwork) > 0 {
		include,_ := vector_space_collect_include_mask(vs)
		color := vector_pattern_overlap(pat) ? ui_theme_color(&app.ui,.Diff_Modified) : pack_rgba8(80,224,240,210)
		for &item,k in vs.items {
			if item.kind != .Artwork || !include[k] || item.curve.group != 0 { continue }
			c := draw_from_item(&item)
			b := draw_bounds(c)
			flipped := c
			if pat.alternate_flip {
				clone := item
				clone.pos_mm = pat.base_center_mm*2-item.pos_mm-item.size_mm
				clone.rot_deg += 180
				flipped = draw_from_item(&clone)
			}
			for j in 0 ..< pat.count_2 {
				for i in 0 ..< pat.count_1 {
					if i == 0 && j == 0 { continue }
					off := pat.step_1_mm*f64(i)+pat.step_2_mm*f64(j)
					flip := pat.alternate_flip && (j*pat.count_1+i)%2 == 1
					mid := (b.min+b.max)*0.5
					if flip { mid = pat.base_center_mm*2-mid }
					center := vector_mm_to_screen(vs,vr,mid+off)
					if vector_offscreen(vr,center,b.max-b.min,vs.zoom) { continue }
					draw_curve_ui(app,vr,flip ? flipped : c,true,false,off,color)
				}
			}
		}
	}
	input := &app.ui.input
	if s.tool != .Off && !node_cache { draw_edit_tint(app,vr) }
	for piece in pieces {
		if piece.target >= 0 {
			_,current := flat_visible_projections(&vs.items[piece.target],app.diff.active,app.diff.mode)
			if current == PROJ_ID_NONE { continue }
		}
		copy := piece.target != piece.origin
		if !copy && (vs.items[piece.source].selected || s.tool == .Nodes) { continue }
		curve := piece.curve
		curve.selected = false
		draw_curve_ui(app,vr,curve,false,copy)
	}
	if s.tool == .Nodes {
		art := make([dynamic]Draw_Curve,context.temp_allocator)
		box := app.ui.box_select
		cached_hover := node_cache && !live && !(box.active && box.in_vector)
		if cached_hover {
			c := &app.vector_cache.artwork
			if rect_contains(vr,input.mouse_pos) && !app.ui.mouse_over_ui && app.palette.kind == .None {
				p := vector_screen_to_mm(vs,vr,input.mouse_pos)
				r := 8.0/f64(max(vs.zoom,0.01))
				if staged {
					// The old index may contain deleted slots. Pick only live sources.
					for &it in vs.items {
						if it.kind != .Artwork || it.curve.group != 0 { continue }
						if it.curve.kind == .Line && it.rot_deg == 0 && !draw_overlaps({p-{r,r},p+{r,r}},{it.pos_mm,it.pos_mm+it.size_mm}) { continue }
						append(&art,draw_from_item(&it))
					}
				} else {
					for i in draw_query_sources(c,{p-{r,r},p+{r,r}},&app.profiler.sample) { append(&art,draw_from_item(&vs.items[i])) }
				}
			}
		} else if node_cache && live && !staged {
			// Stationary controls were bound with the source stream.
			c := &app.vector_cache.artwork
			if c.node_preview {
				for slot in c.node_slots {
					it := &vs.items[slot]
					if it.curve.nodes != 0 { append(&art,draw_from_item(it)) }
				}
			}
			for i in c.slots {
				it := &vs.items[i]
				if c.moving[i] && it.kind == .Artwork && it.curve.group == 0 { append(&art,draw_from_item(it)) }
			}
		} else if !staged || !live { art = draw_collect(vs) }
		hover,node := -1,-1
		if box.active && box.in_vector {
			r := rect_from_points(box.start_pos,input.mouse_pos)
			crossing := input.mouse_pos.x < box.start_pos.x
			draw_edit_select(art[:],s.mode,{action=.Box,p=vector_screen_to_mm(vs,vr,{r.x0,r.y0}),
				drag=vector_screen_to_mm(vs,vr,{r.x1,r.y1}),crossing=crossing,additive=input.shift,subtract=input.ctrl},
				roots=draw_box_paths(app,art[:],crossing))
		} else if !live && rect_contains(vr,input.mouse_pos) && !app.ui.mouse_over_ui && app.palette.kind == .None {
			hover,node = draw_edit_hit(art[:],vector_screen_to_mm(vs,vr,input.mouse_pos),vs.zoom,s.mode)
		}
		for c,i in art {
			if c.group != 0 { continue }
			if cached_hover {
				if i == hover && node < 0 { draw_curve_ui(app,vr,c,true,false,{},pack_rgba8(255,193,82,255)) }
				continue
			}
			if live && c.nodes != 0 { draw_curve_ui(app,vr,c,true,false,{},pack_rgba8(142,155,175,100)) }
			if node_cache && live && app.vector_cache.artwork.node_resident.y > 0 {
				if !app.vector_cache.artwork.lines_only { draw_curve_ui(app,vr,path_preview(c,s.preview),stroke=false) }
				continue
			}
			draw_curve_ui(app,vr,path_preview(c,s.preview))
			if i == hover && node < 0 { draw_curve_ui(app,vr,c,true,false,{},pack_rgba8(255,193,82,255)) }
		}
		if hover >= 0 && node >= 0 {
			pixel := vector_mm_to_screen(vs,vr,draw_points(art[hover])[node])
			ui_push_quad(&app.ui.draw_list,UI_Quad{rect={pixel.x-6,pixel.y-6,pixel.x+6,pixel.y+6},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},border_color=pack_rgba8(255,193,82,255),flags_border=16<<16})
		}
	} else {
		for &item in vs.items {
			if item.kind != .Artwork || item.curve.group != 0 || !item.selected { continue }
			draw_curve_ui(app,vr,path_preview(draw_from_item(&item),s.preview))
		}
	}
	if s.tool != .Off && s.snapped {
		draw_marker(&app.ui,vr,vector_mm_to_screen(vs,vr,s.snap_point),pack_rgba8(60,255,186,255))
	}
	if s.tool == .Off || s.tool == .Nodes || s.tool == .Prefix || app.palette.kind != .None { return }
	mouse := vector_screen_to_mm(vs,vr,input.mouse_pos)
	if s.tool == .Offset {
		ed := &app.offset_edit
		if rect_contains(vr,input.mouse_pos) && !ed.scrubbing {
			ed.anchor,ed.has_anchor = mouse,true
		} else if ed.has_anchor && (ed.active || ed.scrubbing) {
			mouse = ed.anchor
		} else { return }
	} else if !rect_contains(vr,input.mouse_pos) { return }
	p := s.pressed ? s.down : mouse
	if s.tool == .Profile { return }
	if s.tool == .Contours {
		for c in draw_pick_contours(app,p) { draw_curve_ui(app,vr,c,true) }
		return
	}
	delta := s.pressed ? mouse-s.down : Vec2_f64{}
	if draw_len(delta)*f64(vs.zoom) < 3 { delta = {} }
	point,drag,origin,guides := draw_placement(vs,s,p,delta,input.shift,input.ctrl)
	p = point
	if guides { draw_direction_guides(app,vr,origin) }
	pixel := vector_mm_to_screen(vs,vr,p)
	accent := ui_theme_color(&app.ui,.Diff_Modified)
	if s.tool == .Arc && s.mode != 1 && s.count == 2 && draw_len(p-s.p) > 1e-8 {
		pixel = vector_mm_to_screen(vs,vr,s.p+(p-s.p)*(draw_len(s.q-s.p)/draw_len(p-s.p)))
	}
	draw_marker(&app.ui,vr,pixel,accent)
	if s.pressed && s.tool == .Pen && s.mode != 2 && drag != {} {
		tip := vector_mm_to_screen(vs,vr,p+drag)
		draw_segment_quad(&app.ui,vr,pixel,tip,accent)
		draw_marker(&app.ui,vr,tip,accent)
	}
	if s.tool == .Mirror || s.tool == .Offset {
		if !app.headless && s.tool == .Offset {
			if src := draw_selected_source(vs); len(src)>0 {
				if s.pending { return }
				out,other,_ := draw_solve(app,p,src)
				for c in out { draw_curve_ui(app,vr,c,true) }
				for c in other { draw_curve_ui(app,vr,c,true) }
				return
			}
		}
		for c in draw_transform(vs,s^,p,1,true) { draw_curve_ui(app,vr,c,true) }
		if s.tool == .Offset && s.mode == 2 {
			for c in draw_transform(vs,s^,p,-1,true) { draw_curve_ui(app,vr,c,true) }
		}
	}
	if s.count == 0 { return }
	curves,n := draw_construct(s^,p,drag)
	for c in curves[:n] { draw_curve_ui(app,vr,c,true) }
	if n == 0 { draw_segment_quad(&app.ui,vr,vector_mm_to_screen(vs,vr,s.p),pixel,accent) }
}
