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
Auto_Select :: enum { Components, Sheets, Text, Nodes, Everything, Same_Type }
Draw_Action :: enum { Import, Combine, Topology, Frame_Source, Connected, Auto_Select, All, Box, Transform, Tool, Begin, Mode, Point, Select, Layer, Delete, Delete_Nodes, Copy, Bind, Unbind, Join_Style, Offset_Distance }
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
	changed, pressed, position_edit: bool,
	down,pen_node: Vec2_f64,
	preview: Cmd_Draw,
	dragging, snapped: bool,
	snap_point: Vec2_f64,
}

PACKED_OVERLAY :: u8(4)
PACKED_ART :: u8(5)

pack_workspace_item :: proc(vs: ^Vector_Space_State, i: int) -> Packed_Flat_Item {
	if i < len(vs.items) { return pack_flat_item(vs.items[i]) }
	c := &vs.curves[i - len(vs.items)]
	p := draw_pack_curve(art_to_draw(vs,c), c.id, c.parent_id)
	p.source_comp_idx,p.token_str_id = art_ids(vs,c)
	return p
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
			parent := p.parent_id != 0 ? p.parent_id : FLAT_ITEM_NONE
			append(&vs.curves, art_from_draw(vs,draw_unpack(p), p.id, parent,{p.source_comp_idx,p.token_str_id}))
		}
	} else { append(&vs.items, unpack_flat_item(p)) }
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
	return it.kind == .Part && it.part_group_id == group && !it.missing && !it.detached
}

// Curves live contiguously in vs.curves. Tools operate on a command-local list in drawing order.
draw_view_curve :: proc(c: ^Art_Curve, poses: ^App_State) -> Draw_Curve {
	view := art_to_draw(&poses.vector_space,c)
	if art_in_transform(c) && poses.preview.gpu_active { apply_curve_delta(&view,poses.preview) }
	return view
}

draw_collect :: proc(vs: ^Art_Geometry) -> [dynamic]Draw_Curve {
	out := make([dynamic]Draw_Curve, 0, len(vs.curves), context.temp_allocator)
	for &c in vs.curves { append(&out,art_to_draw(vs,&c)) }
	return out
}

draw_commit :: proc(vs: ^Vector_Space_State, art: []Draw_Curve,preserve_nodes := false) {
	defer art_selection(vs)
	base := len(vs.items)
	j := 0
	for &ac, i in vs.curves {
		c := art[j]
		j += 1
		old := art_to_draw(vs,&ac)
		if old == c { continue }
		vector_note_selection(vs, base + i)
		if !c.selected && vs.selected_item == ac.id { vs.selected_item = FLAT_ITEM_NONE }
		if c.selected { vs.selected_item = ac.id }
		old.targets = c.targets
		if old.layer != c.layer { vs.contours.valid = false }
		old.selected, old.nodes, old.layer = c.selected, c.nodes, c.layer
		if old == c {
			ac.targets = c.targets
			art_set_selected(&ac, c.selected)
			ac.nodes, ac.layer = c.nodes, c.layer
			continue
		}
		parent := ac.parent_id
		rot := ac.rot_deg
		vector_include_slot(&vs.pose_range, base + i)
		a,b := art_ids(vs,&ac)
		if !preserve_nodes && c.a != old.a { a = 0 }
		if !preserve_nodes && c.b != old.b { b = 0 }
		ac = art_from_draw(vs,c, ac.id, parent,{a,b})
		ac.rot_deg = rot
	}
	for c in art[j:] {
		vs.next_item_id += 1
		append(&vs.curves, art_from_draw(vs,c, vs.next_item_id))
		if c.selected { vs.selected_item = vs.next_item_id }
	}
	if j < len(art) { vector_index_items(vs) }
}

draw_selected :: proc(vs: ^Vector_Space_State) -> bool {
	for &c in vs.curves { if art_selected(&c) { return true } }
	return false
}

arrange_pick_artwork :: proc(app: ^App_State,p: Vec2_f64) -> (idx,part: int) {
	if app.draw.parts_only { return -1,-1 }
	return draw_pick(&app.vector_space,p,true)
}

draw_pick :: proc(vs: ^Vector_Space_State,p: Vec2_f64,include_generated := false) -> (idx,part: int) {
	idx,part = -1,-1
	best := 7.0/f64(max(vs.zoom,0.01))
	for piece in path_near(vs,p,best,include_generated=include_generated) {
		d := draw_len(draw_eval(piece.curve,draw_near(piece.curve,p))-p)
		if d <= best { idx,part,best = piece.source,piece.target,d }
	}
	return
}

// Imported contours are read through the same adapter for snapping and copying.
draw_contours :: proc(vs: ^Vector_Space_State,it: ^Flat_Item, out: ^[dynamic]Draw_Curve,closed_only := false,layer := Proj_Layer.Cut,snap := Vec2_f64{},radius := 0.0,styles: ^[dynamic]u32 = nil) {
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
		if styles != nil && !closed_only && lp.is_open == 0 && Proj_Layer(lp.layer) != .Score { continue }
		// Preserve the projection's layer and slot styling without duplicating
		// silhouette or engraving geometry in a second outline buffer.
		defer if styles != nil {
			tag := lp.is_outer != 0 ? u32(0) : (lp.is_slot & 1 != 0 ? u32(4) : u32(1))
			if Proj_Layer(lp.layer) == .Score { tag = 2 }
			if Proj_Layer(lp.layer) == .Engrave { tag = 3 }
			for len(styles^) < len(out^) { append(styles,tag) }
		}
		draw_pool_loop(pp,lp,pos,deg,b,out,local,radius)
	}
}

draw_pool_loop :: proc(pp: ^Proj_Pool,lp: Packed_Proj_Loop,pos: Vec2_f64,deg: f64,b: BBox2_f64,out: ^[dynamic]Draw_Curve,local := Vec2_f64{},radius := 0.0) {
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

// Resolve hover and commit with the same screen tolerance. Edges take
// priority over material, including on the empty side of a hole.
draw_pick_contours :: proc(app: ^App_State,p: Vec2_f64) -> []Draw_Curve {
	vs := &app.vector_space
	pad := 6.0/f64(max(vs.zoom,0.01))
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	for i := len(vs.items)-1; i >= 0; i -= 1 {
		it := vs.items[i]
		if it.kind != .Part || it.missing { continue }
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
	if vs.warp.owner != 0 {
		for i in 0 ..< warp_count(&vs.warp.mesh) {
			if !vs.warp.selected[i] { snap_candidate(&feature,p,warp_control(&vs.warp,i),&best) }
		}
	}
	curves := make([dynamic]Draw_Curve,0,32,context.temp_allocator)
	if vs.warp.owner == 0 || editing {
		for piece in path_near(vs,p,best,editing) {
			if editing && piece.curve.nodes != 0 {
				if piece.target < 0 {
					c := piece.curve
					for pt,j in draw_points(c) {
						if draw_node_allowed(c,j,1) && c.nodes & (u8(1)<<uint(j)) == 0 { snap_candidate(&feature,p,pt,&best) }
					}
				}
				continue
			}
			if piece.curve.kind == .Line && snap_line_outside(p,piece.curve.a,piece.curve.b,best) { continue }
			append(&curves,piece.curve)
		}
	}
	for &it in vs.items {
		if it.kind != .Part { continue }
		pos,_ := flat_item_world_pose(vs,&it)
		h := flat_item_local_size_mm(vs,&it)*0.5
		if draw_len(p-pos-h) <= draw_len(h)+best { draw_contours(vs,&it,&curves,snap=p,radius=best) }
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

draw_extend :: proc(art: ^[dynamic]Draw_Curve,i: int,p: Vec2_f64,mode: int) -> bool {
	c := art^[i]
	if c.kind == .Circle { return false }
	start := mode == 2 || mode == 1 && draw_near(c,p) < 0.5
	len_t := f64(2)
	if c.kind == .Arc { len_t = 2*math.PI/math.abs(c.v.x)-1 }
	if c.kind == .Line {
		for other in art^ {
			box := draw_bounds(other)
			len_t = max(len_t,1+(draw_len(box.min-c.a)+draw_len(box.max-box.min))/draw_len(c.b-c.a))
		}
	}
	lo,hi := f64(1),1+len_t
	if start { lo,hi = -len_t,0 }
	span := draw_sub(c,lo,hi)
	end := start ? lo-1 : hi+1
	roots := make([dynamic]f64,0,16,context.temp_allocator)
	for other,j in art^ {
		if i == j || other.group != c.group { continue }
		clear(&roots)
		draw_roots(span,other,lo,hi,&roots)
		for k in roots {
			if start && k < -1e-8 { end = max(end,k) }
			if !start && k > 1+1e-8 { end = min(end,k) }
		}
	}
	if end < lo || end > hi { return false }
	r := start ? draw_sub(c,end,1) : draw_sub(c,0,end)
	if !draw_valid(r) { return false }
	art^[i] = r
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

draw_chords :: proc(c: Draw_Curve,lo,hi: f64,out: ^[dynamic]Draw_Chord,depth := 0,tol := 0.002) {
	if depth < 12 && c.kind == .Cubic &&
	   max(point_to_segment_dist2d(c.u,c.a,c.b),point_to_segment_dist2d(c.v,c.a,c.b)) > tol {
		mid := (lo+hi)*0.5
		draw_chords(draw_sub(c,0,0.5),lo,mid,out,depth+1,tol)
		draw_chords(draw_sub(c,0.5,1),mid,hi,out,depth+1,tol)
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
draw_offset_crosses :: proc(path: []Draw_Curve,splits: [][dynamic]f64 = nil,profile := false,cancel: ^bool = nil,tol := 0.002) -> bool {
	found := false
	Extent :: struct { box: BBox2_f64, index: int }
	order := make([]Extent,len(path),context.temp_allocator)
	chords := make([dynamic]Draw_Chord,context.temp_allocator)
	start := make([]int,len(path)+1,context.temp_allocator)
	for c,i in path {
		start[i] = len(chords)
		if profile && (c.kind == .Line || c.kind == .Cubic) {
			append(&chords,Draw_Chord{c.a,0})
			draw_chords(c,0,1,&chords,tol=tol)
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
		draw_extent_query(tree,x.box,&nearby)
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

// Avoid re-solving the same preview during UI animation and confirmation.
// Content-addressed via Artifact_Cache keyed on selection, side, join, distance, and cursor.
draw_transform :: proc(vs: ^Vector_Space_State,s: Draw_State,p: Vec2_f64,side: f64,preview := false) -> []Draw_Curve {
	if s.tool == .Offset {
		src := make([dynamic]Draw_Curve,context.temp_allocator)
		for &c in vs.curves {
			if !art_selected(&c) || c.group != 0 { continue }
			append(&src,art_to_draw(vs,&c))
		}
		side_bit := side < 0 ? i8(-1) : i8(1)
		net_h := ac_hash_begin(.Offset_Network)
		ac_hash_val(&net_h,side_bit)
		ac_hash_val(&net_h,s.join)
		ac_hash_val(&net_h,s.distance_mm)
		ac_hash_slice(&net_h,src[:])
		net_key := ac_hash_finish(net_h)
		if s.distance_mm > 0 {
			if cached,ok := ac_get_slice(&vs.artifacts,net_key,Draw_Curve); ok {
				if preview { return cached }
				out := make([]Draw_Curve,len(cached),context.temp_allocator)
				copy(out,cached)
				return out
			}
		}
		h := ac_hash_begin(.Offset_Curves)
		ac_hash_val(&h,side_bit)
		ac_hash_val(&h,s.join)
		ac_hash_val(&h,s.distance_mm)
		ac_hash_val(&h,p)
		ac_hash_slice(&h,src[:])
		key := ac_hash_finish(h)
		if cached,ok := ac_get_slice(&vs.artifacts,key,Draw_Curve); ok {
			if preview { return cached }
			out := make([]Draw_Curve,len(cached),context.temp_allocator)
			copy(out,cached)
			return out
		}
		network := false
		computed := draw_offset_at(src[:],p,side,s.join,s.distance_mm,&network)
		cache_key := (network && s.distance_mm > 0) ? net_key : key
		_ = ac_put_slice(&vs.artifacts,cache_key,computed,vs.allocator)
		return computed
	}
	origin,axis := p,Vec2_f64{0,1}
	if s.tool == .Mirror {
		if s.mode == 1 {
			origin,axis = s.p,p-s.p
			if s.count == 0 || draw_len(axis) < 1e-8 { return nil }
		} else if s.mode == 3 { axis = {1,0} }
	}
	source := make([dynamic]Draw_Curve,context.temp_allocator)
	for &c in vs.curves {
		if art_selected(&c) && c.group == 0 { append(&source,draw_mirror(art_to_draw(vs,&c),origin,axis)) }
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
draw_faces :: proc(src: []Draw_Curve,cancel: ^bool = nil,exterior := false) -> [dynamic][]Draw_Curve {
	faces := make([dynamic][]Draw_Curve,context.temp_allocator)
	edges := make([dynamic]Draw_Curve,context.temp_allocator)
	splits := make([][dynamic]f64,len(src),context.temp_allocator)
	for &ts in splits { ts = make([dynamic]f64,context.temp_allocator) }
	// A fill and its receiving part can follow nearly identical cubics.
	// Bracket crossings down to the endpoint weld tolerance in that case.
	_ = draw_offset_crosses(src,splits,true,cancel,exterior ? OFFSET_JOIN_TOL : 0.002)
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
				if exterior {
					reverse := make([]Draw_Curve,1,context.temp_allocator)
					reverse[0] = draw_reverse(r)
					append(&faces,reverse)
				}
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
		if area := draw_area2(ring[:]); area > 1e-10 || exterior && area < -1e-10 { append(&faces,ring[:]) }
	}
	return faces
}

draw_profile_source :: proc(app: ^App_State) -> []Draw_Curve {
	vs := &app.vector_space
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	for piece in path_display(vs) { append(&src,piece.curve) }
	for &it in vs.items {
		if it.kind == .Part && !it.missing && it.proj_id != PROJ_ID_NONE { draw_contours(vs,&it,&src) }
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
			for &c in vs.curves { if draw_bounds(art_to_draw(vs,&c)).min.x < 210 { art_set_selected(&c, true) } }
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
		testing.expect_value(t,len(vs.curves),3202+(tool == .Offset ? len(out) : len(profile)))
		testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
		testing.expect_value(t,len(vs.curves),3202)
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

draw_node_allowed :: proc(c: $T,j,mode: int) -> bool {
	if c.group != 0 || c.warp_output || mode >= 4 { return false }
	if j < 2 { return mode != 3 && !(c.kind == .Circle && j == 1) }
	return mode != 2 && (c.kind == .Cubic || (j == 2 && c.kind != .Line))
}

// Auto picks points first. Segment and path filters expose only strokes.
// The low four bits of targets are explicit points. Bit 4 is a stroke.
// nodes is the derived transform mask, including shared ends of neighbours.
EDIT_STROKE :: u8(16)
EDIT_NAMES := [6]string{"","Auto","Anchors","Handles","Segments","Paths"}

draw_edit_hit :: proc(vs: ^Vector_Space_State,p: Vec2_f64,mode: int) -> (idx,node: int) {
	idx,node = -1,-1
	r := 8.0/f64(max(vs.zoom,0.01))
	slots := make([dynamic]int,context.temp_allocator)
	draw_near_slots(vs,p,r,&slots)
	slice.sort(slots[:])
	best := r*r
	if mode < 4 {
		for i in slots {
			c := art_to_draw(vs,&vs.curves[i])
			for pt,j in draw_points(c) {
				if !draw_node_allowed(c,j,mode) { continue }
				d := pt-p
				if ds := draw_dot(d,d); ds < best { idx,node,best = i,j,ds }
			}
		}
	}
	if idx >= 0 || mode == 2 { return }
	if mode != 3 {
		for i in slots {
			c := art_to_draw(vs,&vs.curves[i])
			if c.group != 0 || c.warp_output { continue }
			b := draw_bounds(c)
			if p.x < b.min.x-r || p.x > b.max.x+r || p.y < b.min.y-r || p.y > b.max.y+r { continue }
			d := draw_eval(c,draw_near(c,p))-p
			if ds := draw_dot(d,d); ds < best { idx,best = i,ds }
		}
	}
	// Direct points and strokes take precedence over the thin tangent lines.
	if idx < 0 && (mode == 1 || mode == 3) {
		best = r*0.5
		for i in slots {
			c := art_to_draw(vs,&vs.curves[i])
			if c.kind != .Cubic || !draw_node_allowed(c,2,mode) { continue }
			pts := draw_points(c)
			for j in 2 ..= 3 {
				if d := point_to_segment_dist2d(p,pts[j-2],pts[j]); d < best { idx,node,best = i,j,d }
			}
		}
	}
	return
}

draw_end_key :: proc(c: $T,p: Vec2_f64) -> [4]i64 {
	return {i64(math.round(p.x*1e6)),i64(math.round(p.y*1e6)),i64(c.group),i64(c.island)}
}

Edit_Mask :: struct {
	group: u32,
	kind: Draw_Kind,
	nodes,targets: u8,
	selected,warp_output: bool,
}

edit_masks :: proc(vs: ^Vector_Space_State) -> []Edit_Mask {
	out := make([]Edit_Mask,len(vs.curves),context.temp_allocator)
	for &e,i in vs.curves { out[i] = {e.group,e.kind,e.nodes,e.targets,art_selected(&e),art_warp_output(&e)} }
	return out
}

commit_edit_masks :: proc(vs: ^Vector_Space_State,masks: []Edit_Mask) {
	for m,i in masks {
		e := &vs.curves[i]
		if e.nodes == m.nodes && e.targets == m.targets && art_selected(e) == m.selected { continue }
		vector_note_curve_selection(vs,i)
		e.nodes,e.targets = m.nodes,m.targets
		art_set_selected(e,m.selected)
		if m.selected { vs.selected_item = e.id }
		else if vs.selected_item == e.id { vs.selected_item = FLAT_ITEM_NONE }
	}
	art_selection(vs)
}

draw_resolve_edit :: proc(vs: ^Vector_Space_State,art: []$T,shared := true) {
	for &c in art {
		if c.group != 0 || c.warp_output { c.targets = 0 }
		c.selected = c.targets & EDIT_STROKE != 0
		c.nodes = c.targets & 15
		if c.selected { c.nodes |= c.kind == .Circle ? 5 : 3 }
	}
	if !shared { return }
	contour_table_sync(vs)
	for node in 0 ..< len(vs.contours.offsets)-1 {
		incident := art_incident(&vs.contours,u32(node))
		if len(incident) < 2 { continue }
		selected := false
		for end in incident {
			c := &art[end/2]
			if c.nodes & (u8(1)<<uint(end%2)) != 0 || c.kind == .Arc && c.nodes&4 != 0 {
				selected = true
				break
			}
		}
		if !selected { continue }
		for end in incident {
			c := &art[end/2]
			if !c.warp_output && c.kind != .Circle && !(c.kind == .Arc && c.nodes&4 != 0) {
				c.nodes |= u8(1)<<uint(end%2)
			}
		}
	}
}

// Select the newly created strokes when the edit tool remains active.
draw_adopt_strokes :: proc(app: ^App_State) {
	defer art_selection(&app.vector_space)
	if app.draw.tool != .Nodes { return }
	app.draw.mode = 1
	for &c,i in app.vector_space.curves {
		if c.nodes != 0 || art_selected(&c) { art_note_change(&app.vector_space,i) }
		c.targets, c.nodes = 0, 0
		if art_selected(&c) && c.group == 0 && !art_warp_output(&c) {
			c.targets = EDIT_STROKE
			c.nodes = c.kind == .Circle ? 5 : 3
		}
	}
}

// Preview and commit use exactly the same selection arithmetic.
draw_edit_select :: proc(vs: ^Vector_Space_State,art: []$T,mode: int,cmd: Cmd_Draw,i := -1,j := -1) {
	hits := make([]u8,len(art),context.temp_allocator)
	paths := cmd.action == .Connected || mode == 5
	ids := art_membership(vs)
	auto_window := cmd.action == .Box && mode == 1 && !cmd.crossing
	if cmd.action == .Box {
		box := BBox2_f64{cmd.p,cmd.drag}
		// A window over part of a path edits its points. Only promote
		// fully enclosed paths, so boxing two corners can still dissolve them.
		candidates := make([dynamic]int,context.temp_allocator)
		draw_query_slots(vs,box,&candidates)
		outside: []bool
		if auto_window {
			outside = make([]bool,len(art),context.temp_allocator)
			for k in candidates {
				if bbox_inside_mm(draw_bounds(art_to_draw(vs,&vs.curves[k])),box) { hits[k] = EDIT_STROKE }
			}
			for id,k in ids { if hits[k] == 0 { outside[id] = true } }
		}
		for k in candidates {
			c := art_to_draw(vs,&vs.curves[k])
			hits[k] = 0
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
			for end in art_incident(&vs.contours,vs.curves[i].ends[j]) { hits[end/2] |= u8(1)<<uint(end%2) }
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
	draw_resolve_edit(vs,art,cmd.additive || cmd.subtract || !(paths || auto_window || cmd.action == .All))
}

draw_node_slots :: proc(curves: []$T, slots: ^[dynamic]int) -> []int {
	clear(slots)
	for &c,i in curves {
		if c.nodes != 0 { append(slots,i) }
	}
	return slots^[:]
}

draw_node_bounds :: proc(vs: ^Vector_Space_State,preview := Cmd_Draw{},gesture: ^[2]int = nil,grab: ^Vec2_f64 = nil,slots: []int = nil) -> (count: int,b: BBox2_f64,ok: bool) {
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
	n := slots == nil ? len(vs.curves) : len(slots)
	for k in 0 ..< n {
		idx := slots == nil ? k : slots[k]
		ac := &vs.curves[idx]
		if ac.nodes == 0 { continue }
		if gesture != nil {
			if gesture.x == 0 { gesture.y = int(ac.id) }
			gesture.x += 1
		}
		c := path_preview(art_to_draw(vs,ac),preview)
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
	contour_table_sync(vs)
	links := make([]int,2*len(art),context.temp_allocator)
	for &link,k in links {
		ends := art_incident(&vs.contours,vs.curves[k/2].ends[k%2])
		if len(ends) > 2 && art[k/2].nodes & (u8(1)<<uint(k%2)) != 0 {
			app_set_status(app,"Separate the branches before deleting this junction")
			return false
		}
		link = len(ends) == 2 ? ends[0]+ends[1]-k : -1
	}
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
		vs.curves[k/2].ends = {vs.curves[k/2].ends[k%2],vs.curves[end/2].ends[end%2]}
		art[k/2],remove[k/2] = bridge,false
	}
	kept := 0
	for ac, j in vs.curves {
		if remove[j] {
			if ac.id == vs.selected_item { vs.selected_item = FLAT_ITEM_NONE }
			continue
		}
		vs.curves[kept] = ac
		art[kept] = art[j]
		kept += 1
	}
	resize(&vs.curves, kept)
	draw_commit(vs, art[:kept])
	vector_space_recompute_ids(vs)
	return true
}

// This storage outlives project switches. The worker never borrows the
// editable item array, and the UI reads output only after the pool's acquire.
Draw_Solve :: struct {
	cancel: bool,
	cancel_epoch: u64,
	dispatched_gen: u64,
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

draw_solve_in_flight :: proc(pool: ^Worker_Pool, job: ^Draw_Solve) -> bool {
	return job.dispatched_gen > intrinsics.atomic_load_explicit(&pool.completed_gen, .Acquire)
}

draw_solve_destroy :: proc(s: ^Draw_Solve) {
	delete(s.source)
	delete(s.prepared.clean)
	delete(s.prepared.ordered)
	delete(s.prepared.loops)
	delete(s.prepared.chains)
	delete(s.prepared.region)
	delete(s.prepared.paths)
	delete(s.prepared.ends)
	delete(s.result)
	delete(s.other)
	delete(s.preview)
	delete(s.preview_other)
	s^ = {}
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
	s,job := &app.draw,&app.vector_cache.solve
	both := s.tool == .Offset && s.mode == 2
	same := job.tool == s.tool && len(job.source)==len(src)
	if same {
		for c,i in src { if c != job.source[i] { same = false; break } }
	}
	if worker_pool_active_job(&app.pool) != .None {
		if draw_solve_in_flight(&app.pool,job) && (!same || job.both != both || job.join != s.join ||
		   commit && (job.distance != s.distance_mm || job.mouse != p)) {
			_ = cancel_epoch_bump(&job.cancel_epoch)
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
	epoch := cancel_epoch_bump(&job.cancel_epoch)
	job.tool,job.mouse,job.both,job.join,job.distance = s.tool,p,both,s.join,s.distance_mm
	if worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=draw_solve_worker,user_data=job,cancel_epoch=&job.cancel_epoch,expected_epoch=epoch}) {
		job.dispatched_gen = intrinsics.atomic_load_explicit(&app.pool.dispatched_gen,.Acquire)
	} else {
		job.tool = .Off
	}
	return job.preview[:],job.preview_other[:],false
}

draw_selected_source :: proc(vs: ^Vector_Space_State) -> []Draw_Curve {
	src := make([dynamic]Draw_Curve,context.temp_allocator)
	for &c in vs.curves {
		if art_selected(&c) && c.group == 0 { append(&src,art_to_draw(vs,&c)) }
	}
	return src[:]
}

draw_auto_select :: proc(app: ^App_State, filter: Auto_Select, projection: ^Vector_Space_State = nil) {
	vs := projection
	if vs == nil { vs = canvas_space(app) }
	scoped := false
	expand := filter == .Same_Type
	items: bit_set[Flat_Item_Kind]
	curves: bit_set[Draw_Kind]
	for &it in vs.items {
		if it.selected {
			scoped = true
			if !expand { break }
			items += {it.kind}
		}
	}
	if expand || !scoped {
		for &c in vs.curves {
			if art_selected(&c) || c.targets != 0 {
				scoped = true
				if !expand { break }
				curves += {c.kind}
			}
		}
	}
	if expand && !scoped { return }
	// Keep an explicit point selection intact when filtering it by Nodes or Everything.
	if scoped && filter == .Everything {
		app_set_status(app,"Auto select  /  Kept current selection")
		return
	}
	nodes := filter == .Nodes
	vs.selected_item = FLAT_ITEM_NONE
	count := 0
	for &it, i in vs.items {
		eligible := expand || !scoped || it.selected
		selected := false
		if eligible {
			switch filter {
			case .Components: selected = it.kind == .Part
			case .Sheets: selected = it.kind == .Sheet
			case .Text: selected = it.kind == .Label
			case .Same_Type: selected = it.kind in items && !arrange_hidden(vs,&it)
			case .Everything: selected = it.kind != .Group
			case .Nodes:
			}
		}
		if it.selected != selected {
			vector_note_selection(vs, i)
			it.selected = selected
		}
		if selected { vs.selected_item = it.id; count += 1 }
	}
	base := len(vs.items)
	for &c, i in vs.curves {
		art := c.group == 0
		eligible := (expand || !scoped || art_selected(&c)) && !app.draw.parts_only
		selected := false
		targets, mask := u8(0), u8(0)
		if nodes && art && !art_warp_output(&c) {
			if !eligible {
				targets, mask = c.targets, c.nodes
				selected = art_selected(&c)
			} else {
				targets = c.kind == .Circle ? 1 : 3
				mask = targets
			}
		} else if eligible && art && (filter == .Everything || expand && c.kind in curves) {
			selected = true
			if expand && projection != nil {
				targets,mask = EDIT_STROKE,c.kind == .Circle ? 5 : 3
			}
		}
		if art_selected(&c) != selected || c.targets != targets || c.nodes != mask {
			vector_note_selection(vs, base + i)
			art_set_selected(&c, selected)
			c.targets, c.nodes = targets, mask
		}
		if selected { vs.selected_item = c.id }
		if selected || targets != 0 { count += 1 }
	}
	art_selection(vs)
	s := &app.draw
	if projection != nil { s.mode = nodes ? 2 : 1 }
	else { s^ = {layer=s.layer,join=s.join,tool=nodes ? .Nodes : .Off,mode=nodes ? 2 : 1,parts_only=s.parts_only} }
	app_set_status(app,"Auto select %v  /  %d items",filter,count)
}

draw_clear_artwork_selection :: proc(vs: ^Vector_Space_State) {
	clear(&vs.contours.selected)
	base := len(vs.items)
	for &c, i in vs.curves {
		if !art_selected(&c) && c.targets == 0 && c.nodes == 0 { continue }
		vector_note_selection(vs, base + i)
		art_set_selected(&c, false)
		c.targets, c.nodes = 0, 0
		if vs.selected_item == c.id { vs.selected_item = FLAT_ITEM_NONE }
	}
}

draw_unique_slots :: proc(slots: []int) -> []int {
	slice.sort(slots)
	n := 0
	for slot in slots {
		if n == 0 || slots[n-1] != slot { slots[n] = slot; n += 1 }
	}
	return slots[:n]
}

draw_filter_nodes :: proc(vs: ^Vector_Space_State,art: []Edit_Mask,mode: int) {
	for &c in art {
		if mode == 2 { c.targets = c.nodes & 3 }
		if mode == 3 { c.targets = c.nodes & 12 }
		if mode >= 4 { c.targets &= EDIT_STROKE }
	}
	draw_resolve_edit(vs,art)
}

// Validate the entire gesture before writing any of its curves.
draw_transform_nodes :: proc(app: ^App_State,cmd: Cmd_Draw,picked: []Edit_Mask = nil) -> bool {
	vs := canvas_space(app)
	defer { app.draw.preview = {} }
	slots := app.vec_edit_slots[:]
	if picked != nil || len(slots) == 0 || app.vec_edit_revision != vs.revision {
		tmp := make([dynamic]int,context.temp_allocator)
		contour_table_sync(vs)
		slots = picked != nil ? draw_node_slots(picked,&tmp) : vs.contours.selected[:]
	}
	if len(slots) == 0 {
		app_set_status(app,"Select geometry to transform")
		return false
	}
	edited := make([]Draw_Curve,len(slots),context.temp_allocator)
	invalid := false
	for idx,i in slots {
		c := art_to_draw(vs,&vs.curves[idx])
		if picked != nil { c.selected,c.nodes,c.targets = picked[idx].selected,picked[idx].nodes,picked[idx].targets }
		edited[i] = draw_edit_curve(c,cmd,&invalid)
		if invalid {
			app_set_status(app,"Transform would collapse a curve")
			return false
		}
	}
	if picked != nil { commit_edit_masks(vs,picked) }
	contour_table_sync(vs)
	from,to,join := art_snap_join(vs,slots,edited,cmd)
	preserve := !join
	app.draw.position_edit = preserve
	changed := join
	for idx,i in slots {
		if art_to_draw(vs,&vs.curves[idx]) != edited[i] { changed = true; break }
	}
	if !changed { return true }
	for idx,i in slots {
		ac := &vs.curves[idx]
		c := edited[i]
		slot := len(vs.items)+idx
		vector_note_selection(vs,slot)
		vector_include_slot(&vs.pose_range,slot)
		ac.u,ac.v = c.u,c.v
		for ref,j in ac.ends {
			if ac.kind == .Circle && j == 1 { continue }
			if join && ref == from { ac.ends[j] = to; continue }
			vs.art_nodes[ref].position = j == 0 ? c.a : c.b
		}
		if ct := &vs.contours; len(ct.spatial) != 0 {
			j := ct.spatial_slot[idx]
			ct.spatial[j].box = draw_edit_bounds(c)
			draw_extent_refit(ct.spatial[:],j)
		}
		app.draw.changed = true
	}
	if app.draw.changed {
		vs.revision += 1
		if !preserve { vs.contours.valid = false }
	}
	return true
}

art_select_path :: proc(vs: ^Vector_Space_State,index: int,on: bool) {
	roots := art_membership(vs)
	for i := roots[index]; i >= 0; i = vs.contours.next_member[i]-1 {
		e := &vs.curves[i]
		if art_selected(e) == on { continue }
		vector_note_curve_selection(vs,i)
		art_set_selected(e,on)
		if on { vs.selected_item = e.id }
		else if vs.selected_item == e.id { vs.selected_item = FLAT_ITEM_NONE }
	}
}

draw_execute :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	vs,s := &app.vector_space,&app.draw
	s.changed,s.position_edit = false,false
	if cmd.action == .Begin || cmd.action == .Mode || cmd.action == .Tool { trim_reset(&app.trim) }
	if cmd.action == .Point && cmd.tool == .Trim && (s.tool != .Trim || !s.pressed) { return false }
	if cmd.action == .Point && s.tool == .Trim {
		defer trim_reset(&app.trim)
		if s.pressed && s.pending_revision != vs.revision { s.pressed = false; return false }
		s.pressed = false
		s.changed = trim_execute(app,cmd)
		return s.changed
	}
	if cmd.action == .Topology {
		if vs.warp.owner != 0 || s.parts_only { return false }
		s.changed = art_execute(vs,cmd.topology)
		return s.changed
	}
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
		draw_clear_artwork_selection(vs)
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
				for &c in vs.curves {
					if c.group != 0 || art_warp_output(&c) { continue }
					if draw_box_hit(art_to_draw(vs,&c),box,cmd.crossing) { ordinary_hit = true; break }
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
	if s.tool != .Nodes && (cmd.action == .Select || cmd.action == .Connected) {
		i := cmd.index
		if i>=len(vs.curves) {
			src := artwork_sources(vs)[1]
			j := i-len(vs.curves)
			if src==nil || j>=len(src.curves) { return false }
			return app_execute_command_inner(app,Cmd_Select_Flat{src.curves[j].id,cmd.additive})
		}
		if i < -1 || i < 0 && cmd.action == .Connected { return false }
		if !cmd.additive { app_clear_vector_selection(app) }
		if i < 0 { return true }
		e := &vs.curves[i]
		on := cmd.action == .Connected || !cmd.additive || !art_selected(e)
		if parent := warp_parent_curve(vs,e); parent >= 0 {
			warp_select_children(vs,vs.items[parent].id,on)
		} else {
			art_select_path(vs,i,on)
		}
		return true
	}
	if cmd.action == .Layer {
		s.layer = cmd.layer
		selection := app_selection(app)
		record := len(selection.curve_slots)==0 && len(selection.item_slots)<=app_undo_delta_limit(vector_space_total_count(vs))
		for i in selection.item_slots {
			it := &vs.items[i]
			if it.kind != .Label || it.label_operation == u8(cmd.layer)+1 { continue }
			before := pack_flat_item(it^)
			it.label_operation = u8(cmd.layer)+1
			if record { append(&app.pending_undo_deltas,Undo_Delta_Slot{slot=i,before=before,after=pack_flat_item(it^)}) }
			s.changed = true
		}
		for i in selection.curve_slots {
			e := &vs.curves[i]
			if e.layer == cmd.layer { continue }
			e.layer = cmd.layer
			if s.tool != .Nodes { e.targets = 0 }
			s.changed,vs.contours.valid = true,false
		}
		if s.changed { vs.revision += 1 }
		return true
	}
	if cmd.action == .Import || cmd.action == .Combine {
		ok := cmd.action == .Import ? path_import(app,cmd.file) : path_combine(app,cmd.operation)
		if ok && app.headless { draw_adopt_strokes(app) }
		return ok
	}
	if cmd.action == .Transform && s.tool == .Nodes && !cmd.whole {
		return draw_transform_nodes(app,cmd)
	}
	if s.tool == .Nodes && (cmd.action in bit_set[Draw_Action]{.Point,.Box,.All,.Connected,.Select}) {
		return draw_pick_command(app,vs,cmd)
	}
	#partial switch cmd.action {
	case .Begin:
		if s.tool == .Trim { s.pending_revision = vs.revision }
		if s.tool == .Pen {
			s.pressed = false
			s.pen_node,_,_,_ = draw_placement(vs,s,cmd.p,{},cmd.constrain,cmd.free)
		}
		s.down,s.pressed = cmd.p,true
		return true
	case .Tool:
		return draw_switch_tool(app,vs,cmd)
	case .Join_Style:
		if cmd.mode < 0 || cmd.mode > 2 { return false }
		s.join = Draw_Join(cmd.mode)
		return true
	case .Mode:
		return draw_edit_mode(app,vs,cmd)
	}
	art := draw_collect(vs)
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
			for &c in vs.curves {
				if c.targets & EDIT_STROKE != 0 { continue }
				vs.curves[n] = c
				vs.curves[n].nodes = 0
				n += 1
			}
			resize(&vs.curves,n)
			vs.selected_item = FLAT_ITEM_NONE
			vector_space_recompute_ids(vs)
			s.changed = true
			return true
		}
		for &c in art { c.targets = 0 }
		s.changed = draw_delete_nodes(app,art[:])
		return s.changed
	}
	invalid,committed := false,false
	defer {
		if invalid {
			s.changed = false
			app_set_status(app,"Transform would collapse a curve")
		} else if cmd.action != .Delete && !committed {
			preserve := cmd.action == .Transform
			if s.tool != .Nodes && s.changed {
				for &c in art { c.targets = 0 }
				roots := vs.contours.path_ids[:]
				if !preserve || len(roots) != len(art) { roots = path_ids(art[:]) }
				path_expand(art[:],roots)
			}
			draw_commit(vs,art[:],preserve)
		}
	}
	switch cmd.action {
	case .Import,.Combine,.Topology,.Frame_Source,.Delete_Nodes,.Auto_Select: return false
	case .Connected,.Box,.All,.Select,.Layer: return false
	case .Transform:
		for &c in art {
			r := path_preview(c,cmd,&invalid)
			if invalid { s.preview = {}; return false }
			if r != c { c = r; s.changed = true }
		}
		s.preview = {}
	case .Begin,.Tool,.Join_Style,.Offset_Distance,.Mode: unreachable()
	case .Delete:
		for i := len(vs.curves)-1; i >= 0; i -= 1 {
			if art_selected(&vs.curves[i]) { ordered_remove(&vs.curves,i); s.changed = true }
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
				pos_mm=p, label_operation=u8(s.layer)+1, text_height_mm=8, selected=true, name_str_id=str_pool_intern(&vs.str_pool,"Text"),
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
				app.vector_cache.solve.tool = .Off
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
			draw_resolve_edit(vs,art[:])
			s.tool,s.mode,s.changed = .Nodes,1,true
			app_set_status(app,"Copied %d segments  /  Tab normal",len(curves))
		case .Nodes: unreachable()
		case .Trim: unreachable()
		case .Extend:
			idx,part := draw_pick(vs,cmd.p)
			if idx < 0 { app_set_status(app,"Pick artwork or copy a contour first"); return false }
			if part >= 0 { app_set_status(app,"Trim or extend the free source path"); return false }
			s.changed = draw_extend(&art,idx,cmd.p,s.mode)
			if !s.changed { app_set_status(app,"No intersection in that direction") }
		case .Mirror,.Offset:
			if !draw_selected(vs) {
				idx,target := draw_pick(vs,cmd.p)
				if idx < 0 || target >= 0 { app_set_status(app,"Select artwork or copy contours first"); return false }
				path_select(art[:],idx,true,art_membership(vs))
				return true
			}
			if s.tool == .Mirror && s.mode == 1 && s.count == 0 {
				s.p,s.count = p,1
				return true
			}
			if s.tool == .Mirror {
				if handled,mirrored := warp_mirror_selected(vs,s^,p); handled {
					committed = true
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
				app.vector_cache.solve.tool = .Off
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
							path_retag_tags(&curve.compound,&curve.island,&tags,next)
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
	if key == 'P' { return .Profile }
	for binding in DRAW_KEYS {
		if int(binding.hint.key[0]) == key { return binding.tool }
	}
	return .Off
}

draw_script :: proc(app: ^App_State,args: []string) -> bool {
	if len(args) == 0 { return false }
	c := Cmd_Draw{action=.Tool}
	switch args[0] {
	case "clip": c = {action=.Combine,operation=.Clip}
	case "heal": c = {action=.Tool,tool=.Trim,mode=4}
	case "lasso":
		if len(args) < 5 || len(args)%2 == 0 || app.draw.tool != .Trim || app.draw.mode != 1 { return false }
		c = {action=.Point,stroke=make([]Vec2_f64,len(args)/2,context.temp_allocator)}
		for tok,i in args[1:] {
			v,ok := strconv.parse_f64(tok)
			if !ok || math.is_inf(v) || math.is_nan(v) { return false }
			c.stroke[i/2][i%2] = v
		}
	case "pattern_preview":
		app_begin_vector_pattern(app,{})
		return app.vec_pattern.active
	case "pattern_cancel":
		app_cancel_vector_pattern(app)
		return !app.vec_pattern.active
	case "import":
		if len(args) != 2 { return false }
		c = {action=.Import,file=args[1]}
	case "split","break","join","open","close","reverse":
		if len(args) < 2 { return false }
		id,ok := strconv.parse_int(args[1])
		if !ok || id <= 0 || id > int(max(u32)) { return false }
		c.action,c.topology.edge = .Topology,u32(id)
		for op in Art_Operation {
			if strings.equal_fold(args[0],fmt.tprintf("%v",op)) { c.topology.op = op }
		}
		switch c.topology.op {
		case .Close,.Reverse: if len(args) != 2 { return false }
		case .Split:
			if len(args) != 3 { return false }
			c.topology.t,ok = strconv.parse_f64(args[2])
			if !ok { return false }
		case .Break,.Open,.Join:
			if len(args) != (c.topology.op == .Join ? 5 : 3) { return false }
			c.topology.side,ok = strconv.parse_int(args[2])
			if !ok { return false }
			if c.topology.op == .Join {
				other,valid := strconv.parse_int(args[3])
				if !valid || other <= 0 || other > int(max(u32)) { return false }
				c.topology.other = u32(other)
				c.topology.other_side,ok = strconv.parse_int(args[4])
				if !ok { return false }
			}
		}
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
			if it.selected { count += 1 }
		}
		for &ac in app.vector_space.curves {
			if art_selected(&ac) || ac.targets != 0 { count += 1 }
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
			if it := selected_text(app); it != nil {
				if !ok || k <= 0 || math.is_nan(k) || math.is_inf(k) || len(args) != 2 { return false }
				return app_execute_command(app,Cmd_Set_Label_Height{item_id=it.id,text_height_mm=it.text_height_mm*k,centered=true})
			}
			if !path_scale_active(app) { return false }
			pivot,has = app_selection_midpoint(app)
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
		if !ok || !valid || idx < 0 || idx >= len(app.vector_space.curves) { return false }
		count := 0
		for piece in path_display(&app.vector_space) { if piece.source == idx && piece.target >= 0 { count += 1 } }
		return count == n
	case "expect_curve":
		if len(args) != 6 { return false }
		i,ok := strconv.parse_int(args[1])
		if !ok || i < 0 || i >= len(app.vector_space.curves) { return false }
		r := art_to_draw(&app.vector_space,&app.vector_space.curves[i])
		for actual,j in ([4]f64{r.a.x,r.a.y,r.b.x,r.b.y}) {
			expected,valid := strconv.parse_f64(args[2+j])
			if !valid || math.abs(actual-expected) > 1e-6 { return false }
		}
		return true
	case "select","expect":
		if len(args) != 2 { return false }
		n,ok := strconv.parse_int(args[1])
		if !ok { return false }
		if args[0] == "expect" { return len(app.vector_space.curves) == n }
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
		it := selected_text(app)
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
draw_world :: proc(vs: ^Vector_Space_State,src: ^Art_Geometry) -> []Draw_Curve {
	out := make([dynamic]Draw_Curve,0,len(src.curves),context.temp_allocator)
	for c in draw_collect(src) {
		if c.group == 0 { append(&out,c); continue }
		for &it in vs.items {
			if draw_match(&it,c.group) { append(&out,draw_pose(vs,&it,c)) }
		}
	}
	return out[:]
}

// Walk the actual faces formed by the artwork and the cut, including the
// outside of an isolated ring (a hole). Adjacent filled faces share no stroke.
svg_clip_engraving :: proc(ink,mask: []Draw_Curve) -> []Draw_Curve {
	both := make([]Draw_Curve,len(ink)+len(mask),context.temp_allocator)
	copy(both,ink)
	copy(both[len(ink):],mask)
	boundary := make(map[Draw_Curve]bool,context.temp_allocator)
	out := make([dynamic]Draw_Curve,context.temp_allocator)
	for ring in draw_faces(both,exterior=true) {
		// Probe away from short fragments near tangencies.
		edge := ring[0]
		for c in ring {
			if draw_len(c.b-c.a) > draw_len(edge.b-edge.a) { edge = c }
		}
		p := draw_eval(edge,0.5)+draw_normal(edge,0.5)*OFFSET_JOIN_TOL
		if !path_inside(ink,p) || !path_inside(mask,p) { continue }
		for c in ring {
			boundary[c] = true
			append(&out,c)
		}
	}
	n := 0
	for c in out {
		if boundary[draw_reverse(c)] { continue }
		out[n] = c
		out[n].layer,out[n].group = .Engrave,0
		n += 1
	}
	return out[:n]
}

draw_export_paths :: proc(sb: ^strings.Builder,vs: ^Vector_Space_State,src: ^Art_Geometry,box: BBox2_f64,inks: Sheet_Inks) {
	if len(src.curves) == 0 { return }
	contour_table_sync(src)
	ct := &src.contours
	for path in ct.paths {
		order := ct.order[path.first:path.first+path.count]
		emit :: proc(sb: ^strings.Builder,vs: ^Vector_Space_State,src: ^Art_Geometry,box: BBox2_f64,order: []int,closed: bool,it: ^Flat_Item,inks: Sheet_Inks) {
			names := [Proj_Layer]string{.Cut="OUTER",.Score="SCORE",.Engrave="ENGRAVE"}
			if inks.configured { names[.Cut] = "ARTWORK_CUT" }
			first := &src.curves[order[0]/2]
			role := operation_role(first.layer)
			if role==.Scores && (inks.guides || inks.label_ids[first.id]) { role = .Labels }
			for end,i in order {
				c := art_to_draw(src,&src.curves[end/2])
				if end%2 != 0 { c = draw_reverse(c) }
				if it != nil { c = draw_pose(vs,it,c) }
				if inks.lb!=nil { lb_add(inks.lb,c); continue }
				c.a -= box.min
				c.b -= box.min
				c.u -= box.min
				if c.kind == .Cubic { c.v -= box.min }
				if i == 0 {
					fmt.sbprintf(sb,"  <path data-layer=\"%s\" fill=\"none\" stroke=\"%s\" stroke-width=\"%.2f\" d=\"M %.6f %.6f ",names[c.layer],inks.colors[role],c.layer == .Engrave ? 0.15 : 0.2,c.a.x,c.a.y)
				}
				switch c.kind {
				case .Line: fmt.sbprintf(sb,"L %.6f %.6f ",c.b.x,c.b.y)
				case .Cubic: fmt.sbprintf(sb,"C %.6f %.6f %.6f %.6f %.6f %.6f ",c.u.x,c.u.y,c.v.x,c.v.y,c.b.x,c.b.y)
				case .Circle,.Arc:
					r := draw_len(c.a-c.u)
					if c.kind == .Circle {
						mid := 2*c.u-c.a
						fmt.sbprintf(sb,"A %.6f %.6f 0 0 %d %.6f %.6f ",r,r,int(c.v.x>0),mid.x,mid.y)
					}
					fmt.sbprintf(sb,"A %.6f %.6f 0 %d %d %.6f %.6f ",r,r,int(c.kind == .Arc && math.abs(c.v.x)>math.PI),int(c.v.x>0),c.b.x,c.b.y)
				}
			}
			if inks.lb!=nil { lb_flush(inks.lb,role,closed); return }
			if closed { fmt.sbprint(sb,"Z") }
			fmt.sbprint(sb,"\" />\n")
		}
		if path.group == 0 { emit(sb,vs,src,box,order,path.closed,nil,inks); continue }
		for &it in vs.items {
			if draw_match(&it,path.group) { emit(sb,vs,src,box,order,path.closed,&it,inks) }
		}
	}
}

draw_export_dxf :: proc(sb: ^strings.Builder,vs: ^Vector_Space_State,src: ^Art_Geometry,box: BBox2_f64,guides := false) {
	names := [Proj_Layer]string{.Cut="ARTWORK_CUT",.Score="SCORE",.Engrave="ENGRAVE"}
	aci := [Proj_Layer]int{.Cut=7,.Score=3,.Engrave=6}
	if guides { names[.Score],aci[.Score] = "LABEL",1 }
	for curve in draw_world(vs,src) {
		c := curve
		for p in ([4]^Vec2_f64{&c.a,&c.b,&c.u,&c.v}) {
			p.x -= box.min.x
			p.y = box.max.y-p.y
		}
		name,col := names[c.layer],aci[c.layer]
		r := draw_len(c.a-c.u)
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

draw_inspector :: proc(app: ^App_State,panel: u32) {
	ui,vs,s := &app.ui,&app.vector_space,&app.draw
	sel := app_selection(app)
	selected := len(sel.curve_slots)>0
	if s.tool == .Off {
		if !selected { return }
		if idx := warp_selected(vs); idx >= 0 {
			m: Warp_Mesh
			if warp_read(vs,&vs.items[idx],&m) && m.suspended == 0 { return }
		}
	}
	if s.tool == .Nodes && !selected { return }
	if !insp_section(ui,fmt.tprintf("draw_hdr_%d",panel),"Artwork",fmt.tprintf("%d",len(vs.curves))) { return }
	if s.tool == .Offset {
		ed := &app.offset_edit
		if ed.active {
			ed.rect = insp_input(ui,fmt.tprintf("offset_%d",panel),"Distance",&ed.input,1.8,unit="mm")
		} else {
			value := s.distance_mm == 0 ? "Auto" : fmt.tprintf("%g",s.distance_mm)
			sig,_ := insp_value(ui,fmt.tprintf("###draw_distance_%d",panel),"Distance",value,numeric=true,unit=s.distance_mm==0 ? "" : "mm")
			if sig.pressed { ed.original = s.distance_mm }
			delta,scrub := insp_scrub(ui,sig,0.01,ed.scrubbing)
			if scrub {
				ed.scrubbing = !sig.released
				app_push_command(app,Cmd_Draw{action=.Offset_Distance,p={max(0,ed.original+delta),0}})
			} else if sig.clicked {
				ed.active,ed.rect = true,sig.box.rect
				ui_text_input_set(&ed.input,fmt.tprintf("%g",s.distance_mm))
				ed.input.mark,ed.input.cursor = 0,ed.input.len
			}
		}
		insp_choices_begin(ui,"Join","Corner",3)
		for style in Draw_Join {
			if insp_choice(ui,fmt.tprintf("draw_join_%d",panel),fmt.tprintf("%v",style),int(style),3,s.join==style) {
				app_push_command(app,Cmd_Draw{action=.Join_Style,mode=int(style)})
			}
		}
		ui_pop_parent(ui)
	}
	draw_layer_buttons(app,panel)
}

draw_layer_buttons :: proc(app: ^App_State,panel: u32) {
	ui,vs,sel := &app.ui,&app.vector_space,app_selection(app)
	layer := app.draw.layer
	seen,mixed := false,false
	for i in sel.curve_slots {
		op := vs.curves[i].layer
		mixed = mixed || seen && layer != op
		layer,seen = op,true
	}
	for i in sel.item_slots {
		if vs.items[i].kind != .Label { continue }
		op := label_layer(&vs.items[i])
		mixed = mixed || seen && layer != op
		layer,seen = op,true
	}
	insp_choices_begin(ui,"Layer","Engrave",3)
	for op in ([3]Proj_Layer{.Cut,.Score,.Engrave}) {
		if insp_choice(ui,fmt.tprintf("draw_layer_%d",panel),fmt.tprintf("%v",op),int(op),3,!mixed && layer==op) {
			app_push_command(app,Cmd_Draw{action=.Layer,layer=op})
		}
	}
	ui_pop_parent(ui)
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


k3_kind_u32 :: proc(kind: Draw_Kind) -> u32 {
	switch kind {
	case .Line:   return 0
	case .Arc:    return 1
	case .Circle: return 2
	case .Cubic:  return 3
	}
	return 0
}

k3_pack_curve_gpu :: proc(c: Draw_Curve, base_mm: Vec2_f64, anchor_pad: [2]f32, color: u32, extra_flags: u32) -> K3_Curve_GPU {
	g := K3_Curve_GPU{
		ab         = {f32(c.a.x - base_mm.x), f32(c.a.y - base_mm.y), f32(c.b.x - base_mm.x), f32(c.b.y - base_mm.y)},
		anchor_pad = anchor_pad,
		color      = color,
		kind_flags = k3_kind_u32(c.kind) | extra_flags,
	}
	switch c.kind {
	case .Line:
	case .Arc, .Circle:
		sweep := (c.kind == .Circle && c.v.x == 0) ? f32(2.0 * math.PI) : f32(c.v.x)
		g.uv = {f32(c.u.x - base_mm.x), f32(c.u.y - base_mm.y), sweep, 0}
	case .Cubic:
		g.uv = {f32(c.u.x - base_mm.x), f32(c.u.y - base_mm.y), f32(c.v.x - base_mm.x), f32(c.v.y - base_mm.y)}
	}
	return g
}


draw_preview_curve :: proc(app: ^App_State,vr: Rect,c: Draw_Curve,preview := false,offset := Vec2_f64{},preview_color: u32 = 0, space: ^Vector_Space_State = nil, depths: [2]f32 = {}) {
	ui,vs := &app.ui,space
	if vs == nil { vs = canvas_space(app) }
	a,b := vector_mm_to_screen(vs,vr,c.a+offset),vector_mm_to_screen(vs,vr,c.b+offset)
	u,v: Vec2
	if c.kind != .Line { u = vector_mm_to_screen(vs,vr,c.u+offset) }
	if c.kind == .Cubic { v = vector_mm_to_screen(vs,vr,c.v+offset) }
	// The control hull includes both the live stroke and its handles.
	lo,hi := Vec2{min(a.x,b.x),min(a.y,b.y)},Vec2{max(a.x,b.x),max(a.y,b.y)}
	if c.kind == .Cubic {
		for i in 0..<2 { lo[i],hi[i] = min(lo[i],u[i],v[i]),max(hi[i],u[i],v[i]) }
	} else if c.kind != .Line {
		r := math.sqrt((a.x-u.x)*(a.x-u.x)+(a.y-u.y)*(a.y-u.y))
		lo,hi = u-Vec2{r,r},u+Vec2{r,r}
	}
	if lo.x-4 > vr.x1 || lo.y-4 > vr.y1 || hi.x+4 < vr.x0 || hi.y+4 < vr.y0 { return }
	col := arrange_layer_color(c.layer)
	if c.selected { col = ui_theme_color(ui,.Selection_Outline) }
	if preview { col = preview_color != 0 ? preview_color : pack_rgba8(244,244,250,220) }
	o := vector_overlay(app,vr)
	curve := c
	curve.a,curve.b,curve.u = Vec2_f64(a),Vec2_f64(b),Vec2_f64(u)
	if c.kind == .Cubic { curve.v = Vec2_f64(v) }
	record := k3_pack_curve_gpu(curve,{},{0.75,0},col,0)
	if depths != {} {
		record.kind_flags |= 1<<31
		record.anchor_pad = depths
		o.depth_test = true
	}
	if c.kind == .Line { overlay_add(&o.lines,record) } else { overlay_add(&o.curves,record) }
	if !preview && (space != nil || app.draw.tool != .Off && app.draw.tool != .Contours && app.draw.tool != .Profile) && c.group == 0 && !c.warp_output {
		o.filter = space != nil || app.draw.tool == .Nodes ? u32(app.draw.mode) : 1
		record.kind_flags |= 192 | (u32(c.nodes)<<8)
		overlay_add(&o.handles,record)
	}
}

// The middle record of each range carries its subtree bounds. A miss
// skips the entire range, including curves outside the current camera.
Draw_Extent :: struct {
	box, subtree: BBox2_f64,
	slot: int,
}

draw_extent_build :: proc(a: []Draw_Extent) -> BBox2_f64 {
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
	for child in ([2][]Draw_Extent{a[:m],a[m+1:]}) {
		box := draw_extent_build(child)
		bbox2_expand_point(&b,box.min,&valid)
		bbox2_expand_point(&b,box.max,&valid)
	}
	a[m].subtree = b
	return b
}

// Recompute just the ancestors of a changed leaf, including inward moves.
draw_extent_refit :: proc(a: []Draw_Extent,i: int) -> BBox2_f64 {
	if len(a) <= 16 { return draw_extent_build(a) }
	m := len(a)/2
	if i < m { draw_extent_refit(a[:m],i) }
	if i > m { draw_extent_refit(a[m+1:],i-m-1) }
	b := a[m].box
	valid := true
	for child in ([2][]Draw_Extent{a[:m],a[m+1:]}) {
		q := child[len(child)/2].subtree
		bbox2_expand_point(&b,q.min,&valid)
		bbox2_expand_point(&b,q.max,&valid)
	}
	a[m].subtree = b
	return b
}

draw_edit_bounds :: proc(c: Draw_Curve) -> BBox2_f64 {
	b := draw_bounds(c)
	valid := true
	if c.kind != .Line { bbox2_expand_point(&b,c.u,&valid) }
	if c.kind == .Cubic { bbox2_expand_point(&b,c.v,&valid) }
	return b
}

draw_near_slots :: proc(vs: ^Art_Geometry,p: Vec2_f64,r: f64,out: ^[dynamic]int) {
	d := Vec2_f64{r,r}
	draw_query_slots(vs,{p-d,p+d},out)
}

draw_query_slots :: proc(vs: ^Art_Geometry,box: BBox2_f64,out: ^[dynamic]int) {
	if len(vs.curves) == 0 { return }
	draw_prepare_spatial(vs)
	draw_extent_query(vs.contours.spatial[:],box,out)
}

draw_prepare_spatial :: proc(vs: ^Art_Geometry) {
	if len(vs.curves) == 0 { return }
	contour_table_sync(vs)
	ct := &vs.contours
	if len(ct.spatial) == 0 {
		if ct.spatial.allocator.procedure == nil {
			ct.spatial = make([dynamic]Draw_Extent,vs.allocator)
			ct.spatial_slot = make([dynamic]int,vs.allocator)
		}
		resize(&ct.spatial,len(vs.curves))
		resize(&ct.spatial_slot,len(vs.curves))
		for &ac,i in vs.curves { ct.spatial[i] = {box=draw_edit_bounds(art_to_draw(vs,&ac)),slot=i} }
		draw_extent_order(ct.spatial[:])
		draw_extent_build(ct.spatial[:])
		for &e,i in ct.spatial { ct.spatial_slot[e.slot] = i }
	}
}

draw_overlaps :: proc(a,b: BBox2_f64) -> bool {
	return a.min.x <= b.max.x && a.max.x >= b.min.x && a.min.y <= b.max.y && a.max.y >= b.min.y
}

// Group nearby records in linear time before building the range tree.
// Imported drawings often alternate between distant regions in file order.
draw_extent_order :: proc(a: []Draw_Extent) {
	if len(a) < 256 { return }
	side :: 64
	b := a[0].box
	valid := true
	for &e in a { bbox2_expand_point(&b,e.box.min,&valid); bbox2_expand_point(&b,e.box.max,&valid) }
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

draw_extent_query :: proc(a: []Draw_Extent,b: BBox2_f64,visible: ^[dynamic]int) {
	if len(a) == 0 { return }
	m := len(a)/2
	if !draw_overlaps(a[m].subtree,b) { return }
	batch := a
	if len(a) > 16 {
		draw_extent_query(a[:m],b,visible)
		batch = a[m:m+1]
	}
	for &e in batch {
		if draw_overlaps(e.box,b) { append(visible,e.slot) }
	}
	if len(a) > 16 { draw_extent_query(a[m+1:],b,visible) }
}

apply_curve_delta :: proc(c: ^Draw_Curve,p: Preview_Delta) {
	d := p.delta_mm
	switch p.kind {
	case .None: return
	case .Move:
	case .Rotate:
		c.a = p.pivot_mm + rotate_vec2_cw_deg(c.a-p.pivot_mm,p.angle_deg)
		c.b = p.pivot_mm + rotate_vec2_cw_deg(c.b-p.pivot_mm,p.angle_deg)
		if c.kind != .Line { c.u = p.pivot_mm + rotate_vec2_cw_deg(c.u-p.pivot_mm,p.angle_deg) }
		if c.kind == .Cubic { c.v = p.pivot_mm + rotate_vec2_cw_deg(c.v-p.pivot_mm,p.angle_deg) }
		return
	case .Spacing:
		b := draw_bounds(c^)
		d = spacing_delta(p,(b.min+b.max)*0.5)
	}
	c.a += d
	c.b += d
	if c.kind != .Line { c.u += d }
	if c.kind == .Cubic { c.v += d }
}

draw_preview_pose :: proc(app: ^App_State,it: ^Flat_Item) {
	if !app.preview.gpu_active || !preview_moves(app,it) { return }
	vs := &app.vector_space
	switch app.preview.kind {
	case .None:
	case .Move,.Rotate: apply_item_rigid_transform(vs,it,it.pos_mm,it.rot_deg,app.preview)
	case .Spacing:
		d := spacing_delta(app.preview,flat_item_world_center_mm(vs,it))
		apply_item_delta(vs,it,it.pos_mm,d)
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
	input.keys[1].vk = 'E'
	app_process_keyboard(&app,input)
	testing.expect(t,vector_space_selected_count(vs) == 0)
	sheet := vs.items[0].id
	for _ in 0..<3 {
		if !testing.expect(t,app_execute_command(&app,Cmd_Add_Label{parent_id=sheet,text_height_mm=6,anchor=.Free})) { return }
	}
	testing.expect(t,app_execute_command(&app,Cmd_Select_Flat{flat_id=sheet,additive=true}))
	vs.hidden[vs.items[len(vs.items)-2].id] = true
	app_process_keyboard(&app,input)
	testing.expect(t,!app.auto_select_pending && vector_space_selected_count(vs) >= 3)
	for it in vs.items {
		testing.expect(t,it.selected == (it.kind == .Sheet || it.kind == .Label && !vs.hidden[it.id]))
	}
}

draw_finish_solve :: proc(app: ^App_State) {
	s := &app.draw
	job := &app.vector_cache.solve
	if draw_solve_in_flight(&app.pool,job) && s.tool != job.tool {
		_ = cancel_epoch_bump(&job.cancel_epoch)
		intrinsics.atomic_store_explicit(&job.cancel,true,.Relaxed)
	}
	if s.pending && worker_pool_active_job(&app.pool) == .None {
		app_push_command(app,Cmd_Draw{action=.Point,tool=s.tool,p=s.pending_point,free=true})
	}
}

draw_direction_guides :: proc(app: ^App_State,vr: Rect,origin: Vec2_f64,projection: ^Vector_Space_State = nil) {
	vs := projection
	if vs == nil { vs = canvas_space(app) }
	center := vector_mm_to_screen(vs,vr,origin)
	col := ui_apply_alpha(ui_theme_color(&app.ui,.Selection_Outline),0.65)
	overlay_line(app,vr,{center.x,vr.y0},{center.x,vr.y1},col)
	for slope in ([3]f32{-1,0,1}) {
		overlay_line(app,vr,{vr.x0,center.y+(vr.x0-center.x)*slope},{vr.x1,center.y+(vr.x1-center.x)*slope},col)
	}
}


draw_canvas_markers :: proc(app: ^App_State,vr: Rect) {
	s := &app.draw
	e := &app.instr.edit
	moving := e.canvas ? e.mode == .Move && !e.turning : app.vec_transform_active && app.vec_transform_mode == .Move
	if moving && app.ui.input.shift && app.vec_axis_lock == .None && app.vec_snap.stage == .Off {
		vs := e.canvas ? instr_board_space(app) : canvas_space(app)
		draw_direction_guides(app,vr,app.vec_transform_start_mm,vs)
	}
	if s.tool != .Off && s.snapped {
		draw_marker(&app.ui,vr,vector_mm_to_screen(canvas_space(app),vr,s.snap_point),pack_rgba8(60,255,186,255))
	}
}

draw_canvas :: proc(app: ^App_State,vr: Rect) {
	vs,s := &app.vector_space,&app.draw
	draw_finish_solve(app)
	warp_moving := vs.warp.owner != 0 && (s.preview.action == .Transform || app.warp_job != nil && (!app.warp_job.preview || app.warp_job.pending))

	if app.renderer.initialized {
		viewport := app.k3.overlays[1]
		k3_frame_begin(&app.k3, app.allocator)
		app.k3.overlays[1] = viewport
		app.k3.overlays[0].dim = app.slot_mode || app.draw.parts_only
		app.k3.cb.dim_alpha = (app.slot_mode || app.draw.parts_only) ? CANVAS_PARTS_ALPHA : 1.0
	}
	defer {
		if app.renderer.initialized { k3_finalize_frame_hash(&app.k3, vr) }
		if vs.warp_group_count != 0 && (s.tool == .Nodes || vs.warp_suspended_count > 0) { warp_draw_lattices(app,vr) }
	}
	live := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active || app.inspector_edit.previewing
	if app.renderer.initialized { k3_prepare(app,vr,warp_moving) }
	if warp_moving { warp_canvas(app,vr); return }
	if pat := &app.vec_pattern; pat.active && len(vs.curves) > 0 {
		_, include_curves, _ := vector_space_collect_include_masks(vs)
		color := vector_pattern_overlap(pat) ? ui_theme_color(&app.ui,.Warning) : pack_rgba8(80,224,240,210)
		for &ac, k in vs.curves {
			if !include_curves[k] || ac.group != 0 { continue }
			c := art_to_draw(vs,&ac)
			b := draw_bounds(c)
			flipped := c
			if pat.alternate_flip {
				flipped.a,flipped.b = pat.base_center_mm*2-c.a,pat.base_center_mm*2-c.b
				if c.kind != .Line { flipped.u = pat.base_center_mm*2-c.u }
				if c.kind == .Cubic { flipped.v = pat.base_center_mm*2-c.v }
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
					draw_preview_curve(app,vr,flip ? flipped : c,true,off,color)
				}
			}
		}
	}
	input := &app.ui.input
	if s.tool == .Nodes { app.profiler.sample.filter = s.mode }
	if app.renderer.initialized {
		if s.tool == .Nodes {
			box := app.ui.box_select
			need_art := (box.active && box.in_vector) || (!live && rect_contains(vr,input.mouse_pos) && !app.ui.mouse_over_ui && app.palette.kind == .None)
			hover, node := -1, -1
			if need_art {
				if box.active && box.in_vector {
					art := edit_masks(vs)
					r := rect_from_points(box.start_pos,input.mouse_pos)
					crossing := input.mouse_pos.x < box.start_pos.x
					draw_edit_select(vs,art[:],s.mode,{action=.Box,p=vector_screen_to_mm(vs,vr,{r.x0,r.y0}),
						drag=vector_screen_to_mm(vs,vr,{r.x1,r.y1}),crossing=crossing,additive=input.shift,subtract=input.ctrl})
					for &c,i in art { if k3_select(&app.k3,i,c.selected,c.nodes) { art_note_change(vs,i) } }
				} else {
					hover, node = draw_edit_hit(vs,vector_screen_to_mm(vs,vr,input.mouse_pos),s.mode)
					if hover >= 0 {
						c := art_to_draw(vs,&vs.curves[hover])
						if node < 0 {
							draw_preview_curve(app,vr,c,true,{},pack_rgba8(255,193,82,255))
						} else {
							pixel := vector_mm_to_screen(vs,vr,draw_points(c)[node])
							ui_push_quad(&app.ui.draw_list,UI_Quad{rect={pixel.x-6,pixel.y-6,pixel.x+6,pixel.y+6},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},border_color=pack_rgba8(255,193,82,255),flags_border=16<<16})
						}
					}
				}
			}
			if live {
				for idx in vs.contours.selected {
					draw_preview_curve(app,vr,art_to_draw(vs,&vs.curves[idx]),true,{},pack_rgba8(142,155,175,100))
				}
			}
		}
	} else if s.tool == .Nodes {
		draw_edit_overlay(app,vr)
	} else {
		j := 0
		for &ac,i in vs.curves {
			curve := draw_view_curve(&ac,app)
			if j < len(vs.preview_curves) && vs.preview_slots[j] == i {
				curve = vs.preview_curves[j]
				j += 1
			}
			if ac.group != 0 { continue }
			draw_preview_curve(app,vr,path_preview(curve,s.preview))
		}
	}
	draw_canvas_markers(app,vr)
	if s.tool == .Off || s.tool == .Nodes || s.tool == .Prefix || app.palette.kind != .None { return }
	mouse := vector_screen_to_mm(vs,vr,input.mouse_pos)
	if s.tool == .Trim {
		trim_preview(app,vr,mouse)
		return
	}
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
		for c in draw_pick_contours(app,p) { draw_preview_curve(app,vr,c,true) }
		return
	}
	delta := s.pressed ? mouse-s.down : Vec2_f64{}
	if draw_len(delta)*f64(vs.zoom) < 3 { delta = {} }
	point,drag,origin,guides := draw_placement(vs,s,p,delta,input.shift,input.ctrl)
	p = point
	if guides { draw_direction_guides(app,vr,origin) }
	pixel := vector_mm_to_screen(vs,vr,p)
	accent := ui_theme_color(&app.ui,.Warning)
	if s.tool == .Arc && s.mode != 1 && s.count == 2 && draw_len(p-s.p) > 1e-8 {
		pixel = vector_mm_to_screen(vs,vr,s.p+(p-s.p)*(draw_len(s.q-s.p)/draw_len(p-s.p)))
	}
	draw_marker(&app.ui,vr,pixel,accent)
	if s.pressed && s.tool == .Pen && s.mode != 2 && drag != {} {
		tip := vector_mm_to_screen(vs,vr,p+drag)
		overlay_line(app,vr,pixel,tip,accent)
		draw_marker(&app.ui,vr,tip,accent)
	}
	if s.tool == .Mirror || s.tool == .Offset {
		if !app.headless && s.tool == .Offset {
			if src := draw_selected_source(vs); len(src)>0 {
				if s.pending { return }
				out,other,_ := draw_solve(app,p,src)
				for c in out { draw_preview_curve(app,vr,c,true) }
				for c in other { draw_preview_curve(app,vr,c,true) }
				return
			}
		}
		for c in draw_transform(vs,s^,p,1,true) { draw_preview_curve(app,vr,c,true) }
		if s.tool == .Offset && s.mode == 2 {
			for c in draw_transform(vs,s^,p,-1,true) { draw_preview_curve(app,vr,c,true) }
		}
	}
	if s.count == 0 { return }
	curves,n := draw_construct(s^,p,drag)
	for c in curves[:n] { draw_preview_curve(app,vr,c,true) }
	if n == 0 { overlay_line(app,vr,vector_mm_to_screen(vs,vr,s.p),pixel,accent) }
}

draw_edit_overlay :: proc(app: ^App_State,vr: Rect,projection: ^Vector_Space_State = nil) {
	vs,s,input := projection,&app.draw,&app.ui.input
	if vs == nil { vs = canvas_space(app) }
	live := app.vec_transform_active || app.vec_align.active || app.vec_pattern.active || app.inspector_edit.previewing
	box := app.ui.box_select
	boxing := box.active && box.in_vector == (projection == nil)
	depths: [][2]f32
	if projection != nil {
		live = app.instr.edit.rope
		depths = rope_overlay_depths(app,vr)
	}
	need_art := boxing || (!live && rect_contains(vr,input.mouse_pos) && !app.ui.mouse_over_ui && app.palette.kind == .None)
	if !need_art {
		for &ac,i in vs.curves {
			if ac.group != 0 { continue }
			c := art_to_draw(vs,&ac)
			if projection == nil && live && c.nodes != 0 { draw_preview_curve(app,vr,c,true,{},pack_rgba8(142,155,175,100)) }
			draw_preview_curve(app,vr,path_preview(c,s.preview),space=vs,depths=projection != nil ? depths[i] : [2]f32{})
		}
	} else {
		art := draw_collect(vs)
		hover,node := -1,-1
		if boxing {
			r := rect_from_points(box.start_pos,input.mouse_pos)
			crossing := input.mouse_pos.x < box.start_pos.x
			draw_edit_select(vs,art[:],s.mode,{action=.Box,p=vector_screen_to_mm(vs,vr,{r.x0,r.y0}),
				drag=vector_screen_to_mm(vs,vr,{r.x1,r.y1}),crossing=crossing,additive=input.shift,subtract=input.ctrl})
		} else {
			hover,node = draw_edit_hit(vs,vector_screen_to_mm(vs,vr,input.mouse_pos),s.mode)
		}
		for c,i in art {
			if c.group != 0 { continue }
			if projection == nil && live && c.nodes != 0 { draw_preview_curve(app,vr,c,true,{},pack_rgba8(142,155,175,100)) }
			draw_preview_curve(app,vr,path_preview(c,s.preview),space=vs,depths=projection != nil ? depths[i] : [2]f32{})
			if i == hover && node < 0 { draw_preview_curve(app,vr,c,true,{},pack_rgba8(255,193,82,255),vs,projection != nil ? depths[i] : [2]f32{}) }
		}
		if hover >= 0 && node >= 0 {
			pixel := vector_mm_to_screen(vs,vr,draw_points(art[hover])[node])
			ui_push_quad(&app.ui.draw_list,UI_Quad{rect={pixel.x-6,pixel.y-6,pixel.x+6,pixel.y+6},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},border_color=pack_rgba8(255,193,82,255),flags_border=16<<16})
		}
	}
}

draw_pick_command :: proc(app: ^App_State,vs: ^Vector_Space_State,cmd: Cmd_Draw) -> bool {
	i,j := cmd.index,-1
	s := &app.draw
	mode := s.mode
	pick := cmd
	if cmd.action == .Point {
		i,j = draw_edit_hit(vs,cmd.p,mode)
		if i < 0 && cmd.mode == 1 { return false }
		if i >= 0 && vs.warp.owner != 0 { vs.warp = {} }
		if cmd.drag == {} && !cmd.additive && !cmd.subtract && j >= 0 &&
		   !(j == 2 && vs.curves[i].kind == .Arc) { return art_pick_node(vs,cmd,i,j) }
	} else if cmd.action == .Select || cmd.action == .Connected {
		if cmd.action == .Connected && i < 0 { i,_ = draw_edit_hit(vs,cmd.p,mode) }
		if i < -1 || i >= len(vs.curves) || i < 0 && cmd.action == .Connected { return false }
		if i >= 0 && vs.curves[i].group != 0 {
			app_set_status(app,"Unbind artwork in Arrange before editing")
			return false
		}
		mode,s.mode,pick.action = 1,1,.Connected
	}
	masks := edit_masks(vs)
	draw_edit_select(vs,masks,mode,pick,i,j)
	if app.studio != .Instructions { app_clear_vector_selection(app) }
	if cmd.action == .Point && i >= 0 && cmd.drag != {} {
		to := cmd.p+cmd.drag
		if !cmd.free { to = draw_snap(vs,to) }
		delta := to-cmd.p
		if j >= 0 { delta = to-draw_points(art_to_draw(vs,&vs.curves[i]))[j] }
		move := Cmd_Draw{action=.Transform,drag=delta,scale=1,join_endpoint=!cmd.free,snap_point=to}
		if app.studio == .Instructions {
			commit_edit_masks(vs,masks)
			return instr_art_command(app,move)
		}
		return draw_transform_nodes(app,move,masks)
	}
	commit_edit_masks(vs,masks)
	return true
}

draw_edit_mode :: proc(app: ^App_State,vs: ^Vector_Space_State,cmd: Cmd_Draw) -> bool {
	s := &app.draw
	nodes := s.tool == .Nodes || rope_editing(app)
	if cmd.mode < 1 || cmd.mode > (nodes ? 5 : s.tool == .Trim ? 4 : 3) { return false }
	if nodes && cmd.mode != s.mode {
		art := edit_masks(vs)
		draw_filter_nodes(vs,art,cmd.mode)
		commit_edit_masks(vs,art)
	}
	s.mode,s.count,s.pressed = cmd.mode,0,false
	if nodes { app_set_status(app,"Edit  /  %s",EDIT_NAMES[s.mode]) }
	else { app_set_status(app,"%v  /  Mode %d",s.tool,s.mode) }
	app.notice = .Hidden
	return true
}

draw_switch_tool :: proc(app: ^App_State,vs: ^Vector_Space_State,cmd: Cmd_Draw) -> bool {
	s := &app.draw
	art := edit_masks(vs)
	for &c in art {
		c.nodes = 0
		if cmd.tool == .Off || s.tool == .Nodes && cmd.tool == .Nodes { c.targets = 0 }
		if cmd.tool == .Nodes && s.tool != .Nodes && c.selected && c.group == 0 { c.targets = EDIT_STROKE }
	}
	if cmd.tool == .Nodes {
		if app.studio != .Instructions { app_clear_vector_selection(app) }
		draw_resolve_edit(vs,art)
	} else if cmd.tool == .Off {
		path_expand(art,art_membership(vs))
	}
	commit_edit_masks(vs,art)
	s^ = {layer=s.layer,tool=cmd.tool,mode=1,join=s.join}
	if cmd.tool == .Trim && cmd.mode == 4 { s.mode = 4 }
	if s.tool == .Off {
		if app.studio != .Instructions { app_set_status(app,"Arrange  /  Hybrid") }
	} else { app_set_status(app,"Edit  /  %v    Esc cancel    Tab normal",s.tool) }
	app.notice = .Hidden
	return true
}
