package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

// Off is Normal. Nodes is the idle Edit tool between construction gestures.
Draw_Tool :: enum { Off, Prefix, Line, Rectangle, Pen, Circle, Arc, Nodes, Trim, Extend, Offset, Mirror, Contours, Text }
Draw_Action :: enum { Import, Combine, Frame_Source, Connected, Box, Transform, Tool, Begin, Mode, Point, Select, Layer, Delete, Delete_Nodes, Copy, Bind, Unbind }
Draw_Kind :: enum u8 { Line, Cubic, Arc, Circle }

// Arrange coordinates are Y-down millimeters. Round curves store center in u
// and signed sweep in v.x. A group stores geometry relative to the part center.
Draw_Curve :: struct {
	a,b,u,v: Vec2_f64,
	group, compound, island: u32,
	kind: Draw_Kind,
	layer: Proj_Layer,
	selected: bool,
	nodes: u8,
}

Draw_State :: struct {
	tool: Draw_Tool,
	mode, count: int,
	p,q,handle: Vec2_f64,
	layer: Proj_Layer,
	changed, pressed: bool,
	down: Vec2_f64,
	preview: Cmd_Draw,
	dragging, snapped: bool,
	snap_point: Vec2_f64,
}

PACKED_OVERLAY :: u8(4)
PACKED_ART :: u8(5)

pack_workspace_item :: proc(vs: ^Vector_Space_State, i: int) -> Packed_Flat_Item {
	it := &vs.items[i]
	if it.kind != .Artwork { return pack_flat_item(it^) }
	c := draw_from_item(it)
	return {kind = PACKED_ART, pos_mm = c.a, size_mm = c.b, rot_deg = c.u.x, delta_w_mm = c.u.y,
	        delta_h_mm = c.v.x, text_height_mm = c.v.y, qty = u32(c.kind), part_group_id = c.group,
	        source_body_id=c.compound, source_face_id=c.island, id = it.id, parent_id = it.parent_id, sheet_rank = u16(c.layer), flags = u8(c.selected)}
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
	out := make([dynamic]Draw_Curve,0,vector_space_count_kind(vs,.Artwork),context.temp_allocator)
	for &it in vs.items { if it.kind == .Artwork { append(&out,draw_from_item(&it)) } }
	return out
}

draw_commit :: proc(vs: ^Vector_Space_State,art: []Draw_Curve) {
	j := 0
	for &it in vs.items {
		if it.kind != .Artwork { continue }
		c := art[j]
		j += 1
		old := draw_from_item(&it)
		if old == c { continue }
		if !c.selected && vs.selected_item == it.id { vs.selected_item = FLAT_ITEM_NONE }
		if c.selected { vs.selected_item = it.id }
		old.selected,old.nodes,old.layer = c.selected,c.nodes,c.layer
		if old == c {
			it.selected,it.curve.nodes,it.curve.layer = c.selected,c.nodes,c.layer
			continue
		}
		parent := it.parent_id
		it = draw_item(c,it.id)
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

draw_pick :: proc(vs: ^Vector_Space_State,p: Vec2_f64) -> (idx,part: int) {
	idx,part = -1,-1
	best := 7.0/f64(max(vs.zoom,0.01))
	hit := -1
	for piece in path_display(vs) {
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
draw_contours :: proc(vs: ^Vector_Space_State,it: ^Flat_Item, out: ^[dynamic]Draw_Curve,closed_only := false,layer := Proj_Layer.Cut) {
	pp := &vs.proj_pool
	slot := proj_pool_slot(pp,it.proj_id)
	if slot < 0 { return }
	b := pp.bboxes[slot]
	pos,deg := flat_item_world_pose(vs,it)
	ls := pp.loop_start[slot]
	for lp in pp.loops[ls:ls+pp.loop_count[slot]] {
		if closed_only && (lp.is_open != 0 || Proj_Layer(lp.layer) != layer) { continue }
		for seg in pp.segs[lp.seg_start:lp.seg_start+lp.seg_count] {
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
				for j in 0 ..< int(seg.pt_count) {
					k := int(seg.pt_start)+j
					c.b = flat_map_point_sheet_mm(pos,deg,b,{pp.pts_x[k],pp.pts_y[k]})
					if j > 0 && draw_valid(c) { append(out,c) }
					c.a = c.b
				}
				continue
			}
			if draw_valid(c) { append(out,c) }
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

draw_snap :: proc(vs: ^Vector_Space_State,p: Vec2_f64,editing := false) -> Vec2_f64 {
	best := 10.0/f64(max(vs.zoom,0.01))
	edge := best
	feature,nearest: Vector_Snap
	curves := make([dynamic]Draw_Curve,0,32,context.temp_allocator)
	for piece in path_display(vs) {
		if editing && (vs.items[piece.source].curve.nodes != 0 || piece.origin == piece.target) { continue }
		append(&curves,piece.curve)
	}
	for &it in vs.items {
		if editing && it.kind == .Artwork && it.curve.group == 0 {
			c := draw_from_item(&it)
			if c.nodes != 0 {
				for pt,j in draw_points(c) {
					if draw_node_allowed(c,j,1) && c.nodes & (u8(1)<<uint(j)) == 0 { snap_candidate(&feature,p,pt,&best) }
				}
			} else { append(&curves,c) }
		}
		if it.kind != .Part { continue }
		pos,_ := flat_item_world_pose(vs,&it)
		h := flat_item_local_size_mm(vs,&it)*0.5
		if draw_len(p-pos-h) <= draw_len(h)+best { draw_contours(vs,&it,&curves) }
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

draw_offset_join :: proc(a,b: ^Draw_Curve,corner: Vec2_f64,d: f64,extra: ^[dynamic]Draw_Curve) -> bool {
	if draw_len(a.b-b.a) < OFFSET_JOIN_TOL {
		a.b,b.a = (a.b+b.a)*0.5,(a.b+b.a)*0.5
		return true
	}
	// Use the actual radial directions. Fitted cubic tangents can point
	// backwards at a fold and give an incorrect sweep at a sharp corner.
	u,v := (a.b-corner)/d,(b.a-corner)/d
	turn := draw_cross(u,v)
	if a.kind == .Line && b.kind == .Line && math.abs(turn) > 1e-10 {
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

// Broad phase once for the whole offset. Never recursively intersect an
// adjacent pair of tangent cubic pieces merely to rediscover their joint.
draw_offset_crosses :: proc(path: []Draw_Curve,splits: [][dynamic]f64 = nil) -> bool {
	found := false
	Extent :: struct { box: BBox2_f64, index: int }
	order := make([]Extent,len(path),context.temp_allocator)
	for c,i in path { order[i] = {draw_bounds(c),i} }
	slice.sort_by(order,proc(a,b: Extent) -> bool { return a.box.min.x < b.box.min.x })
	roots := make([dynamic]f64,context.temp_allocator)
	for x,i in order {
		for y in order[i+1:] {
			if y.box.min.x > x.box.max.x { break }
			if y.box.max.y < x.box.min.y || y.box.min.y > x.box.max.y { continue }
			a,b := path[x.index],path[y.index]
			if min(draw_len(a.a-b.a),draw_len(a.b-b.a),draw_len(a.a-b.b),draw_len(a.b-b.b)) < 1e-7 { continue }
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
				if draw_len(p-near) < radius { keep = false; break }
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

draw_parallel :: proc(src: []Draw_Curve,seed: int,d: f64) -> []Draw_Curve {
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
			// An inside fillet can disappear before its neighboring runs do.
			if c.kind != .Arc || !closed { return nil }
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
		if !draw_offset_join(&a,&b,corner,dist,&extra) { cleanup = true; continue }
		out[x] = k%2 == 0 ? draw_reverse(a) : a
		out[y] = mate%2 != 0 ? draw_reverse(b) : b
	}
	append(&out,..extra[:])
	splits := make([][dynamic]f64,len(out),context.temp_allocator)
	for &ts in splits { ts = make([dynamic]f64,context.temp_allocator) }
	result := out[:]
	if draw_offset_crosses(result,splits) || cleanup { result = draw_clean_parallel(src,result,d,splits) }
	return draw_weld_offset(result,closed)
}

Draw_Offset_Cache :: struct {
	source,result: [dynamic]Draw_Curve,
	mouse: Vec2_f64,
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
		changed := cache.mouse != p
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
			cache.mouse = p
			clear(&cache.result)
			append(&cache.result,..draw_offset_at(cache.source[:],p,side))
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

draw_offset_at :: proc(source: []Draw_Curve,p: Vec2_f64,side: f64) -> []Draw_Curve {
	seed := 0
	best,distance := f64(1e30),f64(0)
	for c,i in source {
		box := draw_bounds(c)
		if p.x < box.min.x-best || p.x > box.max.x+best || p.y < box.min.y-best || p.y > box.max.y+best { continue }
		t := draw_near(c,p)
		d := p-draw_eval(c,t)
		if draw_len(d) < best { seed = i; best,distance = draw_len(d),side*draw_dot(d,draw_normal(c,t)) }
	}
	return draw_parallel(source,seed,distance)
}

draw_points :: proc(c: Draw_Curve) -> [4]Vec2_f64 { return {c.a,c.b,c.u,c.v} }

draw_node_allowed :: proc(c: Draw_Curve,j,mode: int) -> bool {
	if c.group != 0 { return false }
	if j < 2 { return mode != 3 && !(c.kind == .Circle && j == 1) }
	return mode != 2 && (c.kind == .Cubic || (j == 2 && c.kind != .Line))
}

draw_node_hit :: proc(vs: ^Vector_Space_State,p: Vec2_f64,mode: int) -> (idx,node: int) {
	idx,node = -1,-1
	best := 8.0/f64(max(vs.zoom,0.01))
	for c,i in draw_collect(vs) {
		for pt,j in draw_points(c) {
			if !draw_node_allowed(c,j,mode) { continue }
			if d := draw_len(pt-p); d < best { idx,node,best = i,j,d }
		}
	}
	return
}

draw_node_select :: proc(art: []Draw_Curve,i,j: int,add,drag: bool) {
	mask := u8(1)<<uint(j)
	was := art[i].nodes & mask != 0
	if drag && was { return }
	if !add { for &c in art { c.nodes = 0 } }
	target := draw_points(art[i])[j]
	for &c,k in art {
		if c.group != 0 { continue }
		for pt,n in draw_points(c) {
			if !(k == i && j == n) && !(j < 2 && n < 2 && draw_len(pt-target) < 1e-7) { continue }
			if add && was { c.nodes &~= u8(1)<<uint(n) } else { c.nodes |= u8(1)<<uint(n) }
		}
	}
}

draw_node_bounds :: proc(vs: ^Vector_Space_State) -> (count: int,b: BBox2_f64,ok: bool) {
	for &it in vs.items {
		if it.kind != .Artwork || it.curve.nodes == 0 { continue }
		c := draw_from_item(&it)
		for p,i in draw_points(c) {
			if c.nodes & (u8(1)<<uint(i)) == 0 { continue }
			bbox2_expand_point(&b,p,&ok)
			count += 1
		}
	}
	return
}

draw_edit_curve :: proc(c: Draw_Curve,cmd: Cmd_Draw) -> Draw_Curve {
	if cmd.action != .Transform || c.nodes == 0 { return c }
	r := c
	for ptr,j in ([4]^Vec2_f64{&r.a,&r.b,&r.u,&r.v}) {
		follow := c.kind == .Cubic && j >= 2 && c.nodes & (u8(1)<<uint(j-2)) != 0 && cmd.align == .None
		if c.nodes & (u8(1)<<uint(j)) == 0 && !follow { continue }
		if cmd.align != .None {
			ptr^ += align_delta(cmd.align,{cmd.p,cmd.drag},{ptr^,ptr^})
		} else {
			old := ptr^
			ptr^ = cmd.p+rotate_vec2_cw_deg(old-cmd.p,cmd.angle)*cmd.scale+cmd.drag
			if cmd.axis == .X { ptr.y = old.y }
			if cmd.axis == .Y { ptr.x = old.x }
		}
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
	return draw_valid(r) ? r : c
}

draw_connected :: proc(art: []Draw_Curve,start: int,add,nodes: bool) {
	if !add { for &c in art { c.selected = false; c.nodes = 0 } }
	ids := path_ids(art)
	for &c,i in art {
		if ids[i] != ids[start] { continue }
		c.selected = true
		if nodes && c.group == 0 { c.nodes = 3 }
	}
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

draw_execute :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	vs,s := &app.vector_space,&app.draw
	s.changed = false
	if cmd.action == .Frame_Source {
		if !draw_execute(app,{action=.Select,index=cmd.index}) { return false }
		return app_execute_command_inner(app,Cmd_Frame_Selection{arrange=true})
	}
	if cmd.action == .Import { return path_import(app,cmd.file) }
	if cmd.action == .Combine { return path_combine(app,cmd.operation) }
	art := draw_collect(vs)
	if cmd.action == .Delete_Nodes {
		s.changed = draw_delete_nodes(app,art[:])
		return s.changed
	}
	defer {
		if cmd.action != .Delete {
			if s.tool != .Nodes && (s.changed || cmd.action == .Tool) { path_expand(art[:]) }
			draw_commit(vs,art[:])
		}
	}
	switch cmd.action {
	case .Import,.Combine,.Frame_Source,.Delete_Nodes: return false
	case .Connected:
		if cmd.index < 0 || cmd.index >= len(art) { return false }
		if !cmd.additive { vector_space_clear_selection(vs) }
		draw_connected(art[:],cmd.index,cmd.additive,s.tool == .Nodes)
	case .Box:
		for &c in art {
			if !cmd.additive && !cmd.subtract { c.nodes = 0 }
			for pt,j in draw_points(c) {
				if !draw_node_allowed(c,j,s.mode) { continue }
				if pt.x < cmd.p.x || pt.x > cmd.drag.x || pt.y < cmd.p.y || pt.y > cmd.drag.y { continue }
				if cmd.subtract { c.nodes &~= u8(1)<<uint(j) } else { c.nodes |= u8(1)<<uint(j) }
			}
		}
	case .Transform:
		for &c in art {
			r := path_preview(c,cmd)
			if r != c { c = r; s.changed = true }
		}
		s.preview = {}
	case .Begin:
		s.down,s.pressed = cmd.p,true
	case .Tool:
		for &c in art { c.nodes = 0 }
		s^ = {layer=s.layer,tool=cmd.tool,mode=1}
		if s.tool == .Off { app_set_status(app,"Arrange  /  Normal") }
		else if s.tool == .Contours { app_set_status(app,"Click a contour or the filled area of a part") }
		else { app_set_status(app,"Edit  /  %v    Esc cancel    Tab normal",s.tool) }
	case .Mode:
		if cmd.mode < 1 || cmd.mode > 3 { return false }
		s.mode,s.count,s.pressed = cmd.mode,0,false
		app_set_status(app,"%v  /  Mode %d",s.tool,s.mode)
	case .Layer:
		s.layer = cmd.layer
		for &c in art {
			if c.selected && c.layer != cmd.layer { c.layer = cmd.layer; s.changed = true }
		}
	case .Select:
		if cmd.index < -1 || cmd.index >= len(art) { return false }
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
		s.pressed = false
		p := cmd.p
		if !cmd.free && s.tool != .Trim && s.tool != .Extend && s.tool != .Nodes && s.tool != .Offset && s.tool != .Contours { p = draw_snap(vs,p) }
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
			s^ = {layer=s.layer, tool=.Off, changed=true}
			app_inspector_begin_edit(app,.Label_Text,vs.selected_item,"Text")
			app_set_status(app,"Enter: new line   Ctrl+Enter: apply   Esc: cancel")
		case .Contours:
			curves := draw_pick_contours(app,p)
			if len(curves) == 0 { app_set_status(app,"Click a contour or the filled area of a part"); return false }
			vector_space_clear_selection(vs)
			for &c in art { c.selected = false }
			for &c in curves { c.selected = true }
			append(&art,..curves)
			s.tool,s.mode,s.changed = .Nodes,1,true
			app_set_status(app,"Copied %d segments  /  Tab normal",len(curves))
		case .Nodes:
			to := cmd.p+cmd.drag
			if !cmd.free && cmd.drag != {} { to = draw_snap(vs,to) }
			i,j := draw_node_hit(vs,cmd.p,s.mode)
			if i < 0 {
				if !cmd.additive { for &c in art { c.nodes = 0 } }
				return true
			}
			draw_node_select(art[:],i,j,cmd.additive,cmd.drag != {} || cmd.mode == 1)
			if cmd.drag != {} {
				delta := to-draw_points(art[i])[j]
				for &c in art {
					r := draw_edit_curve(c,{action=.Transform,drag=delta,scale=1})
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
			out := draw_transform(vs,s^,p,1)
			both := s.tool == .Offset && s.mode == 2
			other: []Draw_Curve
			if both { other = draw_transform(vs,s^,p,-1) }
			if len(out) > 0 && (!both || len(other) > 0) {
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
			if !s.changed { app_set_status(app,"Check for bound paths, branches, crossings or a collapsed offset") }
		case .Line,.Rectangle,.Pen,.Circle,.Arc:
			if s.count == 0 {
				s.p,s.handle,s.count = p,p,1
				if s.tool == .Pen && s.mode != 2 { s.handle += cmd.drag }
				return true
			}
			if s.count == 1 && (s.tool == .Arc || (s.mode == 3 && (s.tool == .Rectangle || s.tool == .Circle))) {
				if draw_len(p-s.p) < 1e-8 { return false }
				s.q,s.count = p,2
				return true
			}
			curves,n := draw_construct(s^,p,cmd.drag)
			if n == 0 { app_set_status(app,"Degenerate geometry. Pick another point"); return false }
			vector_space_clear_selection(vs)
			for &seg in art { seg.selected = false }
			for &c in curves[:n] { c.selected = true; append(&art,c) }
			s.changed = true
			s.count = 0
			if s.tool == .Pen || s.tool == .Line && s.mode == 1 {
				s.p,s.handle,s.count = p,p,1
				if s.tool == .Pen && s.mode != 2 { s.handle += cmd.drag }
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
		if len(args) != 3 && len(args) != 5 { return false }
		v: [4]f64
		for tok,i in args[1:] {
			x,ok := strconv.parse_f64(tok)
			if !ok || math.is_inf(x) || math.is_nan(x) { return false }
			v[i] = x
		}
		c = {action=.Point,p={v[0],v[1]},drag={v[2],v[3]},free=args[0]=="free"}
	case "1","2","3": c = {action=.Mode,mode=int(args[0][0]-'0')}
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
	selected := draw_selected(vs)
	if !selected && s.tool == .Off { return }
	ui_section_header(ui,fmt.tprintf("draw_hdr_%d",panel),"ARTWORK",fmt.tprintf("%d",vector_space_count_kind(vs,.Artwork)),.Sheet)
	if s.tool != .Off {
		names := [Draw_Tool][3]string{
			.Off={},.Prefix={"W Line   G Rectangle   E Pen","",""},
			.Line={"Chain","Midpoint","Single"},.Rectangle={"Corners","Center","Three points"},
			.Pen={"Smooth","Corners","Outgoing"},.Circle={"Radius","Diameter","Three points"},
			.Arc={"Start, end, through","Center","Reverse"},.Nodes={"All","Anchors","Handles"},
			.Trim={"Remove","Keep","Split"},.Extend={"Nearest","Start","End"},
			.Offset={"One side","Both sides","Replace"},.Mirror={"Axis","Vertical","Horizontal"},
			.Contours={"Copy part or contour","",""}, .Text={"Click to place text","",""},
		}
		if s.tool == .Prefix {
			for line,i in ([7]string{"W  Line       G  Rectangle","E  Pen         C  Circle","A  Arc         V  Nodes","T  Trim        X  Extend","S  Offset     R  Mirror","B  Text","Shift+C   Copy part or contour"}) {
				_ = ui_label(ui,fmt.tprintf("%s###draw_q_%d_%d",line,panel,i),false,1.4)
			}
		} else {
			_ = ui_label(ui,fmt.tprintf("%v   /   %d  %s###draw_mode_%d",s.tool,s.mode,names[s.tool][s.mode-1],panel),false,1.5)
			hint := s.tool == .Contours ? "Edge = contour    Fill = part" : "1 2 3   Modes    Tab   Normal"
			if s.tool == .Text { hint = "Type in Inspector, then Enter" }
			_ = ui_label(ui,fmt.tprintf("%s###draw_hint_%d",hint,panel),true,1.35)
		}
	}
	layer := s.layer
	for c in draw_collect(vs) { if c.selected { layer = c.layer; break } }
	for op in ([3]Proj_Layer{.Cut,.Score,.Engrave}) {
		if ui_icon_button(ui,fmt.tprintf("%v###draw_layer_%d_%d",op,panel,int(op)),.None,layer==op,false,true).clicked {
			app_push_command(app,Cmd_Draw{action=.Layer,layer=op})
		}
	}
	if selected {
		bound := false
		for c in draw_collect(vs) { if c.selected && c.group != 0 { bound = true; break } }
		if ui_button(ui,fmt.tprintf("%s###draw_bind_%d",bound ? "Unbind" : "Bind to component",panel)).clicked {
			app_push_command(app,Cmd_Draw{action=bound ? .Unbind : .Bind})
		}
		if ui_button(ui,fmt.tprintf("Remove artwork###draw_rm_%d",panel)).clicked { app_push_command(app,Cmd_Draw{action=.Delete}) }
	}
}

draw_segment_quad :: proc(ui: ^UI_State,clip: Rect,a,b: Vec2,color: u32) {
	ui_push_quad(&ui.draw_list,UI_Quad{
		rect={min(a.x,b.x)-2,min(a.y,b.y)-2,max(a.x,b.x)+2,max(a.y,b.y)+2},
		clip_rect={clip.x0,clip.y0,clip.x1,clip.y1},uv_rect={a.x,a.y,b.x,b.y},flags_border=16,color=color,
	})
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
draw_fill :: proc(app: ^App_State,vr: Rect,edges: []Draw_Curve,color: u32,mask := [2]int{}) -> [2]int {
	vs,dl := &app.vector_space,&app.ui.draw_list
	if len(edges) == 0 || dl.count+len(edges)+1 > len(dl.quads)/2 { return {} }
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
		lo,hi = {min(lo.x,l.x),min(lo.y,l.y)},{max(hi.x,h.x),max(hi.y,h.y)}
		ui_push_quad(dl,q)
	}
	last := dl.count
	if hi.x <= vr.x0 || hi.y <= vr.y0 || lo.x >= vr.x1 || lo.y >= vr.y1 { dl.count = first; return {} }
	ui_push_quad(dl,UI_Quad{flags_border=128,color=color,clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},
		rect={lo.x,lo.y,hi.x,hi.y},uv_rect={f32(first),f32(last),f32(mask.x),f32(mask.y)}})
	return {first,last}
}

// Pair coincident ends in source order so later retraced strokes cannot
// interrupt a closed outline. Remove each open chain from the fill copy.
draw_closed_edges :: proc(edges: []Draw_Curve) -> []Draw_Curve {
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

draw_fills :: proc(app: ^App_State,vr: Rect,pieces: []Path_Piece) {
	vs := &app.vector_space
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
			_ = draw_fill(app,vr,batch[:],engrave,mask)
		}
	}
	has_engrave := false
	for &it,i in vs.items {
		if it.kind == .Artwork && it.curve.layer == .Engrave { has_engrave = true }
		if it.kind != .Part { continue }
		_,current := flat_visible_projections(&it,app.diff.active,app.diff.mode)
		if current == PROJ_ID_NONE { continue }
		view := it
		view.proj_id = current
		if app.gpu_preview && view.in_transform {
			switch app.vec_transform_mode {
			case .Move: view.pos_mm += app.preview_delta
			case .Rotate: flat_apply_rotation_around_pivot(vs,&view,it.pos_mm,it.rot_deg,app.vec_rot_pivot_mm,app.vec_rot_snapped_deg)
			case .Spacing:
				d := (flat_item_world_center_mm(vs,&view)-app.vec_rot_pivot_mm)*(app.vec_spacing_scale-1)
				if app.vec_axis_lock == .X { d.y = 0 }
				if app.vec_axis_lock == .Y { d.x = 0 }
				view.pos_mm += d
			}
		}
		pos,_ := flat_item_world_pose(vs,&view)
		size := flat_item_local_size_mm(vs,&view)
		if vector_offscreen(vr,vector_mm_to_screen(vs,vr,pos+size*0.5),size,vs.zoom) { continue }
		clear(&edges)
		draw_contours(vs,&view,&edges,true)
		masks[i] = draw_fill(app,vr,edges[:],pack_rgba8(132,153,183,54))
		clear(&edges)
		draw_contours(vs,&view,&edges,true,.Engrave)
		if len(edges) > 0 && masks[i].y > 0 {
			batches[i+1] = make([dynamic]Draw_Curve,0,len(edges),context.temp_allocator)
			append(&batches[i+1],..edges[:])
		}
	}
	if !has_engrave { return }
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
		art[n] = path_preview(art[n],app.draw.preview)
		if art[n].layer == .Engrave {
			root := ids[n]
			next[n],head[root] = head[root],n+1
		}
		n += 1
	}
	seen := make(map[[3]int]bool,context.temp_allocator)
	for piece in pieces {
		if piece.curve.layer != .Engrave { continue }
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
		closed := draw_closed_edges(edges[:])
		if len(closed) == 0 { continue }
		batch := &batches[piece.target+1]
		if batch^ == nil { batch^ = make([dynamic]Draw_Curve,0,len(edges),context.temp_allocator) }
		append(batch,..closed)
	}
}

draw_curve_ui :: proc(app: ^App_State,vr: Rect,c: Draw_Curve,preview := false,projected := false,offset := Vec2_f64{},preview_color: u32 = 0) {
	ui,vs := &app.ui,&app.vector_space
	a,b := vector_mm_to_screen(vs,vr,c.a+offset),vector_mm_to_screen(vs,vr,c.b+offset)
	u,v := vector_mm_to_screen(vs,vr,c.u+offset),vector_mm_to_screen(vs,vr,c.v+offset)
	col := arrange_layer_color(c.layer)
	if c.selected { col = ui_theme_color(ui,.Selection_Outline) }
	if projected && app.draw.tool != .Off { col = (col & 0x00ffffff) | 0x55000000 }
	if preview { col = preview_color != 0 ? preview_color : pack_rgba8(244,244,250,220) }
	q := UI_Quad{clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=col}
	switch c.kind {
	case .Line: draw_segment_quad(ui,vr,a,b,col)
	case .Cubic:
		q.flags_border = 64
		q.rect = {a.x,a.y,b.x,b.y}
		q.uv_rect = {u.x,u.y,v.x,v.y}
		ui_push_quad(&ui.draw_list,q)
	case .Arc,.Circle:
		r := f32(draw_len(c.a-c.u))*vs.zoom
		start := draw_angle(c.a-c.u)+min(c.v.x,0.0)
		q.flags_border,q.corner_radius = 32,r
		q.rect = {u.x-r-2,u.y-r-2,u.x+r+2,u.y+r+2}
		q.uv_rect = {u.x,u.y,f32(start),f32(math.abs(c.v.x))}
		ui_push_quad(&ui.draw_list,q)
	}
	if app.draw.tool != .Off && app.draw.tool != .Contours && !preview && !projected && c.group == 0 {
		if c.kind == .Cubic {
			draw_segment_quad(ui,vr,a,u,pack_rgba8(130,155,185,180))
			draw_segment_quad(ui,vr,b,v,pack_rgba8(130,155,185,180))
			}
		for pt,j in ([4]Vec2{a,b,u,v}) {
			if !draw_node_allowed(c,j,app.draw.tool == .Nodes ? app.draw.mode : 1) { continue }
			tint := c.nodes & (u8(1)<<uint(j)) != 0 ? pack_rgba8(255,180,64,255) : pack_rgba8(148,196,244,255)
			draw_marker(ui,vr,pt,tint)
		}
	}
}

draw_canvas :: proc(app: ^App_State,vr: Rect) {
	vs,s := &app.vector_space,&app.draw
	live := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active || app.inspector_edit.previewing
	pieces: []Path_Piece
	if live { pieces = path_project(vs,s.preview) } else { pieces = path_display(vs) }
	draw_fills(app,vr,pieces)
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
	if s.tool != .Off {
		ui_push_quad(&app.ui.draw_list,UI_Quad{rect={vr.x0,vr.y0,vr.x1,vr.y1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=pack_rgba8(9,9,11,152)})
	}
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
	for &item in vs.items {
		if item.kind != .Artwork || item.curve.group != 0 || (!item.selected && s.tool != .Nodes) { continue }
		draw_curve_ui(app,vr,path_preview(draw_from_item(&item),s.preview))
	}
	if s.tool != .Off {
		accent := pack_rgba8(255,193,82,255)
		if s.snapped {
			draw_marker(&app.ui,vr,vector_mm_to_screen(vs,vr,s.snap_point),pack_rgba8(60,255,186,255))
		} else if s.tool == .Nodes && !live && rect_contains(vr,input.mouse_pos) && app.palette.kind == .None {
			if i,j := draw_node_hit(vs,vector_screen_to_mm(vs,vr,input.mouse_pos),s.mode); i >= 0 {
				pt := draw_points(draw_collect(vs)[i])[j]
				pixel := vector_mm_to_screen(vs,vr,pt)
				draw_marker(&app.ui,vr,pixel,accent)
				ui_push_quad(&app.ui.draw_list,UI_Quad{rect={pixel.x-6,pixel.y-6,pixel.x+6,pixel.y+6},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},border_color=accent,flags_border=16<<16})
			}
		}
		ui_emit_text(&app.ui,fmt.tprintf("EDIT  /  %v",s.tool), {vr.x0+12,vr.y0+10},accent,vr)
	}
	if s.tool == .Off || s.tool == .Nodes || s.tool == .Prefix || !rect_contains(vr,input.mouse_pos) || app.palette.kind != .None { return }
	mouse := vector_screen_to_mm(vs,vr,input.mouse_pos)
	p := s.pressed ? s.down : mouse
	if s.tool == .Contours {
		for c in draw_pick_contours(app,p) { draw_curve_ui(app,vr,c,true) }
		return
	}
	if !input.ctrl && s.tool != .Trim && s.tool != .Extend && s.tool != .Nodes && s.tool != .Offset { p = draw_snap(vs,p) }
	pixel := vector_mm_to_screen(vs,vr,p)
	accent := pack_rgba8(255,201,76,255)
	draw_marker(&app.ui,vr,pixel,accent)
	if s.pressed && (s.tool == .Pen || s.tool == .Nodes) { draw_segment_quad(&app.ui,vr,pixel,input.mouse_pos,accent) }
	if s.tool == .Mirror || s.tool == .Offset {
		for c in draw_transform(vs,s^,p,1,true) { draw_curve_ui(app,vr,c,true) }
		if s.tool == .Offset && s.mode == 2 {
			for c in draw_transform(vs,s^,p,-1,true) { draw_curve_ui(app,vr,c,true) }
		}
	}
	if s.count == 0 { return }
	curves,n := draw_construct(s^,p,s.pressed ? mouse-s.down : Vec2_f64{})
	for c in curves[:n] { draw_curve_ui(app,vr,c,true) }
	if n == 0 { draw_segment_quad(&app.ui,vr,vector_mm_to_screen(vs,vr,s.p),pixel,accent) }
}
