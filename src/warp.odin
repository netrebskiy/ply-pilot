package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:testing"

// Group tokens and source records are immutable pool entries shared by history.
// Structural groups have no pose. Map the local lattice through the first
// displayed segment so whole-group translations and rotations survive reload.
Warp_Header :: struct {
	bounds: BBox2_f64,
	a,b: Vec2_f64,
	origin: Vec2_f64,
	angle,scale: f64,
	source,cols,rows,count,originals,suspended: u32,
}
Warp_Mesh :: struct {
	using header: Warp_Header,
	delta: [256]Vec2_f64,
}
Warp_Edit :: struct {
	mesh: Warp_Mesh,
	owner: u32,
	first,end: int,
	has_parts,other_art: bool,
	selected: [256]bool,
	origin: Vec2_f64,
	angle,scale: f64,
}
Warp_Action :: enum { Create, Enter, Reset, Resize, Source, Resume, Remove, Apply, Publish }
Cmd_Warp :: struct {
	action: Warp_Action,
	cols,rows: int,
	owner: u32,
}
Warp_Job :: struct {
	edit: Warp_Edit,
	input: []Packed_Flat_Item,
	output: []Draw_Curve,
	samples: []UI_Quad,
	zoom: f64,
	counts: [MAX_LANES]int,
	failed: [MAX_LANES]bool,
	allocator: mem.Allocator,
	revision: u64,
	preview,started,ready,pending: bool,
	next: Warp_Edit,
}

warp_count :: proc(m: ^Warp_Mesh) -> int { return int(m.cols*m.rows) }

warp_store :: proc(vs: ^Vector_Space_State,m: ^Warp_Mesh) -> u32 {
	n := size_of(Warp_Header)+warp_count(m)*size_of(Vec2_f64)
	data := make([]u8,n+4,context.temp_allocator)
	copy(data[:4],transmute([]u8)string("WRP1"))
	mem.copy(&data[4],m,n)
	return str_pool_intern(&vs.str_pool,string(data))
}

warp_is_suspended :: proc(vs: ^Vector_Space_State,g: ^Flat_Item) -> bool {
	if g.kind != .Group || g.token_str_id == 0 { return false }
	data := str_pool_get(&vs.str_pool,g.token_str_id)
	if len(data) < 4+size_of(Warp_Header) || data[:4] != "WRP1" { return false }
	h: Warp_Header
	mem.copy(&h,raw_data(data[4:]),size_of(h))
	return h.suspended != 0
}

warp_read :: proc(vs: ^Vector_Space_State,g: ^Flat_Item,m: ^Warp_Mesh) -> bool {
	if g.kind != .Group { return false }
	data := str_pool_get(&vs.str_pool,g.token_str_id)
	if len(data) < 4+size_of(Warp_Header) || len(data) > 4+size_of(Warp_Mesh) || data[:4] != "WRP1" { return false }
	m^ = {}
	mem.copy(m,raw_data(data[4:]),len(data)-4)
	if m.cols < 2 || m.cols > 16 || m.rows < 2 || m.rows > 16 ||
	len(data) != 4+size_of(Warp_Header)+warp_count(m)*size_of(Vec2_f64) { return false }
	for k in 0 ..< 2 {
		if !(m.bounds.max[k] > m.bounds.min[k]) { return false }
	}
	src := str_pool_get(&vs.str_pool,m.source)
	originals := str_pool_get(&vs.str_pool,m.originals)
	return len(src) > 0 && len(src)%size_of(Packed_Flat_Item) == 0 &&
	       len(originals) > 0 && len(originals)%size_of(Packed_Flat_Item) == 0
}

warp_verify :: proc(vs: ^Vector_Space_State) -> bool {
	active := vs.warp.owner == 0
	for &g in vs.items {
		if g.kind != .Group || g.token_str_id == 0 { continue }
		token := str_pool_get(&vs.str_pool,g.token_str_id)
		if len(token) < 4 || token[:4] != "WRP1" { continue }
		m: Warp_Mesh
		if !warp_read(vs,&g,&m) || warp_folded(&m) { return false }
		if g.id == vs.warp.owner {
			if m != vs.warp.mesh || m.suspended != 0 { return false }
			active = true
		}
		if m.suspended != 0 { continue }
		count := u32(0)
		for it in vs.items {
			if it.parent_id == g.id { return false }
		}
		for &c in vs.curves {
			if c.parent_id != g.id { continue }
			if c.group != 0 { return false }
			count += 1
		}
		if count != m.count || count == 0 { return false }
	}
	return active
}

warp_rest :: proc(m: ^Warp_Mesh,i: int) -> Vec2_f64 {
	w := int(m.cols)
	uv := Vec2_f64{f64(i%w)/f64(w-1),f64(i/w)/f64(m.rows-1)}
	return m.bounds.min+uv*(m.bounds.max-m.bounds.min)
}

// Fold the extrapolated end samples into the adjacent weights.
warp_weights :: proc(t: f64,n: int) -> (idx: [4]int,w: [4]f64) {
	x := clamp(t,0.0,1.0)*f64(n-1)
	i := min(int(x),n-2)
	u := x-f64(i)
	v := 1-u
	w = {-0.5*u*v*v,1-2.5*u*u+1.5*u*u*u,0.5*u+2*u*u-1.5*u*u*u,-0.5*v*u*u}
	idx = {max(0,i-1),i,i+1,min(n-1,i+2)}
	if i == 0 { w[1] += 2*w[0]; w[2] -= w[0]; w[0] = 0 }
	if i == n-2 { w[2] += 2*w[3]; w[1] -= w[3]; w[3] = 0 }
	return
}

warp_eval :: proc(m: ^Warp_Mesh,p: Vec2_f64) -> Vec2_f64 {
	uv := (p-m.bounds.min)/(m.bounds.max-m.bounds.min)
	xs,wx := warp_weights(uv.x,int(m.cols))
	ys,wy := warp_weights(uv.y,int(m.rows))
	d: Vec2_f64
	for y in 0 ..< 4 {
		row: Vec2_f64
		for x in 0 ..< 4 { row += m.delta[ys[y]*int(m.cols)+xs[x]]*wx[x] }
		d += row*wy[y]
	}
	return p+d
}

warp_world :: proc(e: ^Warp_Edit,p: Vec2_f64) -> Vec2_f64 {
	return e.origin+rotate_vec2_cw_deg(p*e.scale,e.angle)
}

warp_control :: proc(e: ^Warp_Edit,i: int,cmd: Cmd_Draw = {}) -> Vec2_f64 {
	p := warp_world(e,warp_rest(&e.mesh,i)+e.mesh.delta[i])
	if !e.selected[i] || cmd.action != .Transform { return p }
	return draw_transform_point(p,cmd)
}

warp_move :: proc(e: ^Warp_Edit,cmd: Cmd_Draw) {
	for i in 0 ..< warp_count(&e.mesh) {
		if !e.selected[i] { continue }
		p := warp_control(e,i,cmd)
		e.mesh.delta[i] = rotate_vec2_cw_deg(p-e.origin,-e.angle)/e.scale-warp_rest(&e.mesh,i)
	}
}

warp_source_point :: proc(e: ^Warp_Edit,c: Draw_Curve,t: f64) -> Vec2_f64 {
	p := t == 0 ? c.a : t == 1 ? c.b : draw_eval(c,t)
	return warp_world(e,warp_eval(&e.mesh,p))
}

// Interpolate at thirds. Subdivide long spans even when all error probes
// coincide with zeros of a localized displacement.
warp_fit :: proc(e: ^Warp_Edit,c: Draw_Curve,lo,hi: f64,a,b: Vec2_f64,depth: int,out: ^[dynamic]Draw_Curve,rate := f64(0)) -> bool {
	if depth > 20 || len(out^) >= 1_000_000 { return false }
	speed := rate
	if depth == 0 {
		// Bound parameter speed in cells so small glyph segments don't pay
		// for subdivision across the entire mesh.
		inv := Vec2_f64{f64(e.mesh.cols-1),f64(e.mesh.rows-1)}/(e.mesh.bounds.max-e.mesh.bounds.min)
		switch c.kind {
		case .Line: speed = draw_len((c.b-c.a)*inv)
		case .Cubic: speed = 3*max(draw_len((c.u-c.a)*inv),draw_len((c.v-c.u)*inv),draw_len((c.b-c.v)*inv))
		case .Circle,.Arc: speed = math.abs(c.v.x)*draw_len(c.a-c.u)*max(inv.x,inv.y)
		}
	}
	h := hi-lo
	r := c
	r.kind,r.a,r.b = .Cubic,a,b
	p := warp_source_point(e,c,lo+h/3)*27-8*a-b
	q := warp_source_point(e,c,lo+2*h/3)*27-a-8*b
	r.u,r.v = (2*p-q)/18,(2*q-p)/18
	mid := warp_source_point(e,c,lo+h*0.5)
	split := h*speed > 1.0
	if !split {
		for t in ([5]f64{0.1,0.25,0.5,0.75,0.9}) {
			if draw_len(draw_eval(r,t)-warp_source_point(e,c,lo+h*t)) > 0.005 { split = true; break }
		}
	}
	if split {
		return warp_fit(e,c,lo,lo+h*0.5,a,mid,depth+1,out,speed) &&
			warp_fit(e,c,lo+h*0.5,hi,mid,b,depth+1,out,speed)
	}
	if !draw_valid(r,true) { return false }
	append(out,r)
	return true
}

Warp_Constants :: struct #align(16) {
	grid,origin,x,y: Vec2,
	offsets: [256]Vec2,
}

Warp_Cache :: struct {
	samples: []UI_Quad,
	generation: u64,
	source,cols,rows: u32,
	bounds: BBox2_f64,
	hash: u64,
	zoom: f64,
}

warp_samples :: proc(j: ^Warp_Job) {
	m := &j.edit.mesh
	lane := lane_idx()
	start,end := lane_range(len(j.input))
	span := m.bounds.max-m.bounds.min
	quads := make([dynamic]UI_Quad,context.temp_allocator)
	for p in j.input[start:end] {
		if !draw_record_valid(p) || p.kind != PACKED_ART { j.failed[lane] = true; break }
		c := draw_unpack(p)
		b := draw_bounds(c)
		cells := (b.max-b.min)/span*Vec2_f64{f64(m.cols-1),f64(m.rows-1)}
		extent := draw_len(b.max-b.min)*j.zoom
		steps := max(1,int(math.ceil(max(cells.x,cells.y)*8)))
		if c.kind != .Line { steps = max(steps,8,int(math.ceil(math.sqrt(extent)*4))) }
		if steps > 4096 || len(quads)+steps > 1_000_000 { j.failed[lane] = true; break }
		a := (c.a-m.bounds.min)/span
		for k in 1 ..= steps {
			point := k == steps ? c.b : draw_eval(c,f64(k)/f64(steps))
			z := (point-m.bounds.min)/span
			append(&quads,UI_Quad{uv_rect={f32(a.x),f32(a.y),f32(z.x),f32(z.y)},flags_border=16,color=arrange_layer_color(c.layer)})
			a = z
		}
	}
	j.counts[lane] = len(quads)
	lane_sync()
	if lane == 0 {
		total := 0
		for n in j.counts { total += n }
		if total > 0 && total <= 1_000_000 && j.failed == {} { j.samples = make([]UI_Quad,total,j.allocator) }
	}
	lane_sync()
	if len(j.samples) > 0 {
		offset := 0
		for n in j.counts[:lane] { offset += n }
		copy(j.samples[offset:],quads[:])
	}
}

warp_bind :: proc(app: ^App_State,e: ^Warp_Edit,vr: Rect) -> bool {
	cache,vs,dl := &app.warp_cache,&app.vector_space,&app.ui.draw_list
	m := &e.mesh
	zoom := f64(vs.zoom)*e.scale
	if cache.source != m.source || cache.bounds != m.bounds || cache.hash != vs.str_pool.hashes[m.source-1] ||
	    cache.cols != m.cols || cache.rows != m.rows || zoom > cache.zoom*2 {
		if app.warp_job == nil { _ = warp_request(app,e,true) }
		if !app.headless { return false }
	}
	if len(cache.samples) == 0 { return false }
	o := m.bounds.min
	cb := new(Warp_Constants,context.temp_allocator)
	cb.grid = {f32(m.cols),f32(m.rows)}
	cb.origin = vector_mm_to_screen(vs,vr,warp_world(e,o))
	cb.x = vector_mm_to_screen(vs,vr,warp_world(e,{m.bounds.max.x,o.y}))-cb.origin
	cb.y = vector_mm_to_screen(vs,vr,warp_world(e,{o.x,m.bounds.max.y}))-cb.origin
	for d,i in m.delta[:warp_count(m)] {
		v := rotate_vec2_cw_deg(d*zoom,e.angle)
		cb.offsets[i] = {f32(v.x),f32(v.y)}
	}
	dl.warp,dl.strokes,dl.stroke_start = cb,cache.samples,dl.count
	dl.stroke_generation,dl.projected_clip = cache.generation,vr
	return true
}

// An affine lattice preserves polynomial curves. Round primitives also
// survive when the two columns form a direct similarity.
Warp_Affine :: struct {
	base,x,y: Vec2_f64,
	linear,round: bool,
}

warp_affine :: proc(m: ^Warp_Mesh) -> Warp_Affine {
	w := int(m.cols)
	span := m.bounds.max-m.bounds.min
	d := m.delta[0]
	a := Warp_Affine{base=d,x=(m.delta[w-1]-d)/span.x,y=(m.delta[warp_count(m)-w]-d)/span.y}
	for i in 0 ..< warp_count(m) {
		p := warp_rest(m,i)-m.bounds.min
		if draw_len(m.delta[i]-d-a.x*p.x-a.y*p.y) > 1e-10 { return {} }
	}
	a.linear = true
	a.round = draw_len(draw_perp(a.x)-a.y) < 1e-12
	return a
}

warp_affine_point :: proc(e: ^Warp_Edit,a: Warp_Affine,p: Vec2_f64) -> Vec2_f64 {
	q := p-e.mesh.bounds.min
	return warp_world(e,p+a.base+a.x*q.x+a.y*q.y)
}

warp_worker :: proc(data: rawptr) {
	j := cast(^Warp_Job)data
	if j.preview { warp_samples(j); return }
	e := &j.edit
	lane := lane_idx()
	start,end := lane_range(len(j.input))
	out := make([dynamic]Draw_Curve,0,end-start,context.temp_allocator)
	affine := warp_affine(&e.mesh)
	for item in j.input[start:end] {
		if item.kind != PACKED_ART || !draw_record_valid(item) { j.failed[lane] = true; break }
		c := draw_unpack(item)
		c.selected = true
		b := draw_bounds(c)
		inside := bbox_inside_mm(b,e.mesh.bounds)
		if affine.linear && (inside || affine.x == {} && affine.y == {}) && (c.kind == .Line || c.kind == .Cubic || affine.round) {
			c.a,c.b = warp_affine_point(e,affine,c.a),warp_affine_point(e,affine,c.b)
			if c.kind != .Line { c.u = warp_affine_point(e,affine,c.u) }
			if c.kind == .Cubic { c.v = warp_affine_point(e,affine,c.v) }
			append(&out,c)
		} else if !warp_fit(e,c,0,1,warp_source_point(e,c,0),warp_source_point(e,c,1),0,&out) {
			j.failed[lane] = true
			break
		}
	}
	j.counts[lane] = len(out)
	lane_sync()
	if lane == 0 {
		total := 0
		for n in j.counts { total += n }
		if total > 0 && total <= 1_000_000 && j.failed == {} {
			j.output = make([]Draw_Curve,total,j.allocator)
		}
	}
	lane_sync()
	if len(j.output) > 0 {
		offset := 0
		for n in j.counts[:lane] { offset += n }
		copy(j.output[offset:],out[:])
	}
}

warp_free :: proc(app: ^App_State) {
	j := app.warp_job
	if j == nil { return }
	delete(j.input,j.allocator)
	delete(j.output,j.allocator)
	delete(j.samples,j.allocator)
	free(j,j.allocator)
	app.warp_job = nil
}

warp_parent_id :: proc(vs: ^Vector_Space_State, parent_id: u32) -> int {
	if parent_id == FLAT_ITEM_NONE { return -1 }
	i := vector_space_find_by_id(vs, parent_id)
	if i < 0 || vs.items[i].kind != .Group || vs.items[i].token_str_id == 0 { return -1 }
	if vs.items[i].warp_first != 0 { return i }
	data := str_pool_get(&vs.str_pool, vs.items[i].token_str_id)
	if len(data) >= 4+size_of(Warp_Header) && data[:4] == "WRP1" {
		h: Warp_Header
		mem.copy(&h, raw_data(data[4:]), size_of(h))
		if h.suspended == 0 { return i }
	}
	return -1
}

warp_parent :: proc(vs: ^Vector_Space_State, it: ^Flat_Item) -> int {
	return warp_parent_id(vs, it.parent_id)
}

warp_parent_curve :: proc(vs: ^Vector_Space_State, c: ^Art_Curve) -> int {
	return warp_parent_id(vs, c.parent_id)
}

warp_select_children :: proc(vs: ^Vector_Space_State,id: u32,value: bool) {
	for &it,i in vs.items {
		if it.parent_id != id { continue }
		vector_note_selection(vs,i)
		it.selected = value
		if value { vs.selected_item = it.id }
		else if vs.selected_item == it.id { vs.selected_item = FLAT_ITEM_NONE }
	}
	base := len(vs.items)
	for &c,i in vs.curves {
		if c.parent_id != id { continue }
		vector_note_selection(vs, base + i)
		art_set_selected(&c, value)
		if value { vs.selected_item = c.id }
		else if vs.selected_item == c.id { vs.selected_item = FLAT_ITEM_NONE }
	}
}

warp_expand_hits :: proc(vs: ^Vector_Space_State, hits: []bool, curve_hits: []bool) {
	for &c, i in vs.curves {
		if !curve_hits[i] { continue }
		if parent := warp_parent_curve(vs, &c); parent >= 0 { hits[parent] = true }
	}
	for &c, i in vs.curves {
		if c.parent_id == FLAT_ITEM_NONE { continue }
		if p := vector_space_find_by_id(vs, c.parent_id); p >= 0 && hits[p] { curve_hits[i] = true }
	}
}

warp_selected :: proc(vs: ^Vector_Space_State) -> int {
	if vs.warp_group_count == 0 { return -1 }
	if vs.selected_item != FLAT_ITEM_NONE {
		if slot := vector_space_find_by_id(vs,vs.selected_item); slot >= 0 {
			it := &vs.items[slot]
			if it.selected {
				id := it.kind == .Group ? it.id : it.parent_id
				if id != FLAT_ITEM_NONE {
					if i := vector_space_find_by_id(vs,id); i >= 0 && vs.items[i].kind == .Group && vs.items[i].token_str_id != 0 { return i }
				}
			}
		} else if cslot := vector_space_find_curve_by_id(vs, vs.selected_item); cslot >= 0 {
			c := &vs.curves[cslot]
			if art_selected(c) && c.parent_id != FLAT_ITEM_NONE {
				if i := vector_space_find_by_id(vs, c.parent_id); i >= 0 && vs.items[i].kind == .Group && vs.items[i].token_str_id != 0 { return i }
			}
		}
	}
	for i in vs.warp_groups {
		g := &vs.items[i]
		if g.selected { return i }
		if first := int(g.warp_first)-1; first >= 0 && first < len(vs.curves) && vs.curves[first].parent_id == g.id && art_selected(&vs.curves[first]) { return i }
	}
	for &it in vs.items {
		if !it.selected { continue }
		id := it.kind == .Group ? it.id : it.parent_id
		if id == FLAT_ITEM_NONE { continue }
		i := vector_space_find_by_id(vs,id)
		if i >= 0 && vs.items[i].kind == .Group && vs.items[i].token_str_id != 0 { return i }
	}
	for &c in vs.curves {
		if !art_selected(&c) || c.parent_id == FLAT_ITEM_NONE { continue }
		i := vector_space_find_by_id(vs, c.parent_id)
		if i >= 0 && vs.items[i].kind == .Group && vs.items[i].token_str_id != 0 { return i }
	}
	return -1
}

// With no ordinary artwork to edit, Tab can open a lone lattice directly.
warp_edit_target :: proc(vs: ^Vector_Space_State) -> int {
	if vs.warp_group_count == 0 { return -1 }
	if idx := warp_selected(vs); idx >= 0 { return idx }
	if vs.warp_group_count != 1 { return -1 }
	idx := -1
	for &it,i in vs.items {
		if it.selected { return -1 }
		if it.kind == .Group && it.warp_first != 0 { idx = i }
	}
	for &c in vs.curves {
		if art_selected(&c) || (c.group == 0 && !art_warp_output(&c)) { return -1 }
	}
	return idx
}

warp_pose :: proc(vs: ^Vector_Space_State,idx: int,e: ^Warp_Edit) -> bool {
	g := &vs.items[idx]
	first := int(g.warp_first)-1
	if first < 0 || first >= len(vs.curves) || vs.curves[first].parent_id != g.id { return false }
	if !warp_read(vs,g,&e.mesh) || e.mesh.suspended != 0 { return false }
	e.owner,e.first,e.scale = g.id,first,1
	c := art_to_draw(&vs.curves[first])
	d := (c.kind == .Circle ? c.u : c.b)-c.a
	base := e.mesh.b-e.mesh.a
	if draw_len(base) > 1e-10 {
		e.scale = draw_len(d)/draw_len(base)
		e.angle = (draw_angle(d)-draw_angle(base))*180/math.PI
	}
	e.origin = c.a-warp_world(e,e.mesh.a)
	return true
}

warp_suspended :: proc(vs: ^Vector_Space_State) -> int {
	if vs.warp_suspended_count == 0 { return -1 }
	if idx := warp_selected(vs); idx >= 0 && warp_is_suspended(vs,&vs.items[idx]) { return idx }
	for i in vs.warp_groups {
		if warp_is_suspended(vs,&vs.items[i]) { return i }
	}
	return -1
}

warp_has_selected :: proc(e: ^Warp_Edit) -> bool {
	if e.owner == 0 { return false }
	for i in 0 ..< warp_count(&e.mesh) {
		if e.selected[i] { return true }
	}
	return false
}

warp_box_hits_edit :: proc(e: ^Warp_Edit,box: BBox2_f64) -> bool {
	for i in 0 ..< warp_count(&e.mesh) {
		p := warp_control(e,i)
		if p.x >= box.min.x && p.y >= box.min.y && p.x <= box.max.x && p.y <= box.max.y { return true }
	}
	return false
}

warp_pick_box :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	vs := &app.vector_space
	box := BBox2_f64{cmd.p,cmd.drag}
	for i in vs.warp_groups {
		if vs.items[i].warp_first == 0 { continue }
		e: Warp_Edit
		if !warp_pose(vs,i,&e) || !warp_box_hits_edit(&e,box) { continue }
		if !warp_enter(app,i) { return false }
		return warp_draw_command(app,cmd)
	}
	return false
}

warp_draw_lattices :: proc(app: ^App_State,vr: Rect) {
	vs := &app.vector_space
	interactive := !app.vec_transform_active && !app.ui.box_select.active
	for i in vs.warp_groups {
		g := &vs.items[i]
		if g.warp_first != 0 {
			if app.draw.tool != .Nodes { continue }
			if g.id == vs.warp.owner {
				e := vs.warp
				if app.draw.preview.action == .Transform { warp_move(&e,app.draw.preview) }
				warp_draw_lattice(app,vr,&e,app.draw.preview.action == .Transform && warp_folded(&e.mesh,2))
				if interactive { warp_draw_controls(app,vr,&e) }
			} else {
				e: Warp_Edit
				if warp_pose(vs,i,&e) {
					warp_draw_lattice(app,vr,&e,false)
					if interactive && warp_controls_visible(app,vr,&e) { warp_draw_controls(app,vr,&e) }
				}
			}
			continue
		}
		if warp_is_suspended(vs,g) {
			warp_draw_suspended(app,vr,g.id)
		}
	}
}

warp_pick_lattice :: proc(app: ^App_State,cmd: Cmd_Draw) -> bool {
	vs := &app.vector_space
	for i in vs.warp_groups {
		if vs.items[i].warp_first == 0 { continue }
		e: Warp_Edit
		if !warp_pose(vs,i,&e) { continue }
		if cmd.action == .Connected {
			if !warp_select_edge(&e,cmd,vs.zoom) { continue }
		} else if warp_hit(&e,cmd.p,vs.zoom) < 0 { continue }
		if !warp_enter(app,i) { return false }
		return warp_draw_command(app,cmd)
	}
	return false
}

warp_enter :: proc(app: ^App_State,idx: int) -> bool {
	if idx < 0 { return false }
	vs := &app.vector_space
	e: Warp_Edit
	if !warp_pose(vs,idx,&e) { return false }
	for &it in vs.items {
		if it.kind == .Part { e.has_parts = true }
		if it.parent_id == e.owner { return false }
	}
	n := u32(0)
	for &c,i in vs.curves {
		if c.parent_id != e.owner {
			if c.group == 0 { e.other_art = true }
			continue
		}
		e.end = i+1
		n += 1
	}
	if e.end-e.first != int(n) { e.first,e.end = 0,0 }
	if n != e.mesh.count || n == 0 || !(e.scale > 1e-10) { app_set_status(app,"Warp children changed. Undo the child edit to restore the lattice."); return false }
	vector_space_clear_selection(vs)
	for &c in vs.curves {
		c.nodes, c.targets = 0, 0
		if c.parent_id == e.owner { art_set_selected(&c, true); vs.selected_item = c.id }
	}
	vs.warp = e
	app.draw = {tool=.Nodes,mode=1,layer=app.draw.layer,join=app.draw.join}
	app_set_status(app,"Edit  /  Auto    G move    R rotate    S scale    Tab normal")
	return true
}

// Keep editable labels and curves alongside the cached deformation input.
// Switching to source mode restores native items under the same group.
warp_originals :: proc(app: ^App_State,remove: bool) -> bool {
	vs := &app.vector_space
	e := &vs.warp
	idx := vector_space_find_by_id(vs,e.owner)
	if idx < 0 { return false }
	g := vs.items[idx]
	data := str_pool_get(&vs.str_pool,e.mesh.originals)
	if len(data) == 0 || len(data)%size_of(Packed_Flat_Item) != 0 { return false }
	src := make([]Packed_Flat_Item,len(data)/size_of(Packed_Flat_Item),context.temp_allocator)
	mem.copy(raw_data(src),raw_data(data),len(data))
	labels := make([dynamic]Flat_Item, 0, len(src), context.temp_allocator)
	curves := make([dynamic]Art_Curve, 0, len(src), context.temp_allocator)
	parent := remove ? g.parent_id : g.id
	for p in src {
		if p.kind == PACKED_ART && draw_record_valid(p) {
			c := draw_unpack(p)
			c.a,c.b = warp_world(e,c.a),warp_world(e,c.b)
			if c.kind != .Line { c.u = warp_world(e,c.u) }
			if c.kind == .Cubic { c.v = warp_world(e,c.v) }
			c.selected = true
			append(&curves, art_from_draw(c, 0, parent))
		} else if p.kind == u8(Flat_Item_Kind.Label) {
			it := unpack_flat_item(p)
			h := flat_item_local_size_mm(vs,&it)*0.5
			it.pos_mm = warp_world(e,it.pos_mm+h)-h*e.scale
			it.rot_deg += e.angle
			it.text_height_mm *= e.scale
			it.selected = true
			it.parent_id = parent
			append(&labels, it)
		} else { return false }
	}
	if !remove {
		m := &e.mesh
		m.suspended = 1
		m.origin,m.angle,m.scale = e.origin,e.angle,e.scale
		vs.items[idx].token_str_id = warp_store(vs,m)
	}
	vector_space_clear_selection(vs)
	if remove {
		ordered_remove(&vs.items, idx)
	}
	at_c, nc := -1, 0
	for c in vs.curves {
		if c.parent_id == g.id {
			if at_c < 0 { at_c = nc }
		} else {
			vs.curves[nc] = c
			nc += 1
		}
	}
	if at_c < 0 { at_c = nc }
	resize(&vs.curves, nc + len(curves))
	for i := nc-1; i >= at_c; i -= 1 { vs.curves[i+len(curves)] = vs.curves[i] }
	for c, i in curves {
		vs.next_item_id += 1
		vs.curves[at_c+i] = c
		vs.curves[at_c+i].id = vs.next_item_id
		vs.selected_item = vs.next_item_id
	}
	for it in labels {
		vs.next_item_id += 1
		lbl := it
		lbl.id = vs.next_item_id
		append(&vs.items, lbl)
		vs.selected_item = vs.next_item_id
	}
	was_nodes := app.draw.tool == .Nodes
	has_label := len(labels) > 0
	vs.warp = {}
	vector_space_recompute_ids(vs)
	if !remove && was_nodes && !has_label {
		app.draw.tool = .Nodes
		draw_adopt_strokes(app)
	} else {
		app.draw.tool = .Off
	}
	if !remove { app_set_status(app,"Editing warp source    Double-click outside or Esc to resume") }
	return true
}

warp_local :: proc(e: ^Warp_Edit,p: Vec2_f64) -> Vec2_f64 {
	return rotate_vec2_cw_deg(p-e.origin,-e.angle)/e.scale
}

warp_reflect_point :: proc(p,a,d: Vec2_f64) -> Vec2_f64 {
	v := p-a
	return a+d*(2*draw_dot(v,d)/draw_dot(d,d))-v
}

warp_mirror_group :: proc(vs: ^Vector_Space_State,idx: int,origin,axis: Vec2_f64) -> bool {
	e: Warp_Edit
	if !warp_pose(vs,idx,&e) { return false }
	g := vs.items[idx]
	cols,rows := int(e.mesh.cols),int(e.mesh.rows)
	p00 := warp_reflect_point(warp_world(&e,e.mesh.bounds.min),origin,axis)
	p10 := warp_reflect_point(warp_world(&e,{e.mesh.bounds.max.x,e.mesh.bounds.min.y}),origin,axis)
	dir_x := p00-p10
	span := (e.mesh.bounds.max-e.mesh.bounds.min)*e.scale
	if draw_len(dir_x) < 1e-10 || !(span.x > 0) || !(span.y > 0) { return false }
	ne := Warp_Edit{origin=p10,angle=draw_angle(dir_x)*180/math.PI,scale=1}
	ne.mesh.bounds = {{0,0},span}
	ne.mesh.cols,ne.mesh.rows = e.mesh.cols,e.mesh.rows
	for y in 0 ..< rows {
		for x in 0 ..< cols {
			old_i := y*cols+(cols-1-x)
			old_w := warp_world(&e,warp_rest(&e.mesh,old_i)+e.mesh.delta[old_i])
			new_l := warp_local(&ne,warp_reflect_point(old_w,origin,axis))
			new_i := y*cols+x
			ne.mesh.delta[new_i] = new_l-warp_rest(&ne.mesh,new_i)
		}
	}
	map_curve_local :: proc(e,ne: ^Warp_Edit,c: Draw_Curve,origin,axis: Vec2_f64) -> Draw_Curve {
		w := c
		w.a,w.b = warp_world(e,c.a),warp_world(e,c.b)
		if w.kind != .Line { w.u = warp_world(e,c.u) }
		if w.kind == .Cubic { w.v = warp_world(e,c.v) }
		m := draw_mirror(w,origin,axis)
		m.a,m.b = warp_local(ne,m.a),warp_local(ne,m.b)
		if m.kind != .Line { m.u = warp_local(ne,m.u) }
		if m.kind == .Cubic { m.v = warp_local(ne,m.v) }
		return m
	}
	src_bytes := str_pool_get(&vs.str_pool,e.mesh.source)
	src_count := len(src_bytes)/size_of(Packed_Flat_Item)
	src_in := make([]Packed_Flat_Item,src_count,context.temp_allocator)
	mem.copy(raw_data(src_in),raw_data(src_bytes),len(src_bytes))
	src_out := make([]Packed_Flat_Item,src_count,context.temp_allocator)
	for p,i in src_in {
		if p.kind != PACKED_ART || !draw_record_valid(p) { return false }
		c := map_curve_local(&e,&ne,draw_unpack(p),origin,axis)
		src_out[i] = draw_pack_curve(c,0,FLAT_ITEM_NONE)
	}
	orig_bytes := str_pool_get(&vs.str_pool,e.mesh.originals)
	orig_count := len(orig_bytes)/size_of(Packed_Flat_Item)
	orig_in := make([]Packed_Flat_Item,orig_count,context.temp_allocator)
	mem.copy(raw_data(orig_in),raw_data(orig_bytes),len(orig_bytes))
	orig_out := make([]Packed_Flat_Item,orig_count,context.temp_allocator)
	axis_deg := draw_angle(axis)*180/math.PI
	for p,i in orig_in {
		out_p := p
		if p.kind == PACKED_ART && draw_record_valid(p) {
			c := map_curve_local(&e,&ne,draw_unpack(p),origin,axis)
			out_p.pos_mm,out_p.size_mm,out_p.rot_deg,out_p.delta_w_mm,out_p.delta_h_mm,out_p.text_height_mm =
				c.a,c.b,c.u.x,c.u.y,c.v.x,c.v.y
		} else if p.kind == u8(Flat_Item_Kind.Label) {
			it := unpack_flat_item(p)
			h := flat_item_local_size_mm(vs,&it)*0.5
			wc := warp_reflect_point(warp_world(&e,it.pos_mm+h),origin,axis)
			out_p.pos_mm = warp_local(&ne,wc)-h*e.scale
			out_p.text_height_mm = it.text_height_mm*e.scale
			out_p.rot_deg = 2*axis_deg-(it.rot_deg+e.angle)-ne.angle
		} else { return false }
		orig_out[i] = out_p
	}
	children := make([dynamic]Draw_Curve,context.temp_allocator)
	for &ac in vs.curves {
		if ac.parent_id != g.id { continue }
		c := draw_mirror(art_to_draw(&ac),origin,axis)
		c.selected = true
		append(&children,c)
	}
	if len(children) == 0 { return false }
	tags := make(map[u32]u32,context.temp_allocator)
	next := vs.next_item_id+2
	for &c in children {
		path_retag_tags(&c.compound,&c.island,&tags,next)
		next += 1
	}
	first := children[0]
	ne.mesh.a = warp_local(&ne,first.a)
	ne.mesh.b = warp_local(&ne,first.kind == .Circle ? first.u : first.b)
	ne.mesh.count = u32(len(children))
	ne.mesh.source = str_pool_intern(&vs.str_pool,string(mem.slice_to_bytes(src_out)))
	ne.mesh.originals = str_pool_intern(&vs.str_pool,string(mem.slice_to_bytes(orig_out)))
	ne.mesh.suspended = 0
	if warp_folded(&ne.mesh) { return false }
	vs.next_item_id += 1
	new_owner := vs.next_item_id
	append(&vs.items,Flat_Item{
		id = new_owner,
		parent_id = g.parent_id,
		kind = .Group,
		name_str_id = g.name_str_id,
		token_str_id = warp_store(vs,&ne.mesh),
	})
	for c in children {
		vs.next_item_id += 1
		ac := art_from_draw(c, vs.next_item_id, new_owner)
		art_set_selected(&ac, true)
		append(&vs.curves, ac)
		vs.selected_item = ac.id
	}
	return true
}

warp_mirror_selected :: proc(vs: ^Vector_Space_State,s: Draw_State,p: Vec2_f64) -> (handled: bool,changed: bool) {
	if vs.warp_group_count == 0 { return false,false }
	groups := make([dynamic]int,context.temp_allocator)
	seen := make(map[int]bool,context.temp_allocator)
	for &it,i in vs.items {
		if !it.selected { continue }
		if it.kind == .Group && it.warp_first != 0 {
			if !seen[i] { seen[i] = true; append(&groups,i) }
		}
	}
	for &ac in vs.curves {
		if !art_selected(&ac) || !art_warp_output(&ac) { continue }
		if parent := warp_parent_curve(vs, &ac); parent >= 0 && !seen[parent] {
			seen[parent] = true
			append(&groups, parent)
		}
	}
	if len(groups) == 0 { return false,false }
	origin,axis := p,Vec2_f64{0,1}
	if s.mode == 1 {
		origin,axis = s.p,p-s.p
		if s.count == 0 || draw_len(axis) < 1e-8 { return true,false }
	} else if s.mode == 3 { axis = {1,0} }
	ordinary := make([dynamic]Draw_Curve,context.temp_allocator)
	for &ac in vs.curves {
		if art_selected(&ac) && ac.group == 0 && !art_warp_output(&ac) {
			c := draw_mirror(art_to_draw(&ac),origin,axis)
			c.selected = true
			append(&ordinary,c)
		}
	}
	vector_space_clear_selection(vs)
	mirrored := false
	for g_idx in groups {
		if warp_mirror_group(vs,g_idx,origin,axis) { mirrored = true }
	}
	if len(ordinary) > 0 {
		tags := make(map[u32]u32,context.temp_allocator)
		next := vs.next_item_id+1
		for &c in ordinary {
			path_retag_tags(&c.compound,&c.island,&tags,next)
			next += 1
			vs.next_item_id += 1
			append(&vs.curves, art_from_draw(c, vs.next_item_id))
			vs.selected_item = vs.next_item_id
		}
		mirrored = true
	}
	if mirrored { vector_space_recompute_ids(vs) }
	return true,mirrored
}

warp_collect :: proc(vs: ^Vector_Space_State,e: ^Warp_Edit,initial: bool,initial_curves: ^[dynamic]Draw_Curve = nil) -> bool {
	src := make([dynamic]Packed_Flat_Item,context.temp_allocator)
	originals := make([dynamic]Packed_Flat_Item,context.temp_allocator)
	curves := make([dynamic]Draw_Curve,context.temp_allocator)
	for &it,i in vs.items {
		if initial ? !it.selected : it.parent_id != e.owner { continue }
		p := pack_workspace_item(vs,i)
		if it.kind == .Label && it.name_str_id != 0 && flat_item_geometric_parent_idx(vs,&it) < 0 {
			proj := vector_space_get_label_proj(vs,&it)
			if proj == nil { return false }
			h := (proj.bbox.max-proj.bbox.min)*0.5
			p.pos_mm = warp_local(e,it.pos_mm+h)-h/e.scale
			p.rot_deg -= e.angle
			p.text_height_mm /= e.scale
			for loop in proj.loops {
				for seg in loop.segments {
					c := Draw_Curve{layer=.Score,selected=true}
					c.a = warp_local(e,flat_map_point_sheet_mm(it.pos_mm,it.rot_deg,proj.bbox,seg.p0))
					c.b = warp_local(e,flat_map_point_sheet_mm(it.pos_mm,it.rot_deg,proj.bbox,seg.p1))
					if seg.kind == .Cubic_Bezier {
						c.kind = .Cubic
						c.u = warp_local(e,flat_map_point_sheet_mm(it.pos_mm,it.rot_deg,proj.bbox,seg.c1))
						c.v = warp_local(e,flat_map_point_sheet_mm(it.pos_mm,it.rot_deg,proj.bbox,seg.c2))
					} else if seg.kind != .Line { return false }
					if draw_valid(c,true) { append(&curves,c) }
				}
			}
		} else { return false }
		append(&originals,p)
	}
	base := len(vs.items)
	for &ac, i in vs.curves {
		if initial ? !art_selected(&ac) : ac.parent_id != e.owner { continue }
		if ac.group != 0 { return false }
		p := pack_workspace_item(vs, base + i)
		c := art_to_draw(&ac)
		c.a,c.b = warp_local(e,c.a),warp_local(e,c.b)
		if c.kind != .Line { c.u = warp_local(e,c.u) }
		if c.kind == .Cubic { c.v = warp_local(e,c.v) }
		p.pos_mm,p.size_mm,p.rot_deg,p.delta_w_mm,p.delta_h_mm,p.text_height_mm = c.a,c.b,c.u.x,c.u.y,c.v.x,c.v.y
		append(&curves,c)
		append(&originals,p)
	}
	if len(curves) == 0 { return false }
	m := &e.mesh
	ok := false
	for c in curves {
		if initial {
			b := draw_bounds(c)
			bbox2_expand_point(&m.bounds,b.min,&ok)
			bbox2_expand_point(&m.bounds,b.max,&ok)
		}
		append(&src,draw_pack_curve(c,0,FLAT_ITEM_NONE))
	}
	if initial {
		for k in 0 ..< 2 {
			if m.bounds.max[k]-m.bounds.min[k] < 1e-6 {
				pad := max(1.0,draw_len(m.bounds.max-m.bounds.min)*0.1)
				m.bounds.min[k] -= pad
				m.bounds.max[k] += pad
			}
		}
	}
	m.originals = str_pool_intern(&vs.str_pool,string(mem.slice_to_bytes(originals[:])))
	m.source = str_pool_intern(&vs.str_pool,string(mem.slice_to_bytes(src[:])))
	if initial_curves != nil { initial_curves^ = curves }
	m.suspended = 0
	return true
}

warp_create :: proc(app: ^App_State) -> bool {
	vs := &app.vector_space
	e := Warp_Edit{scale=1}
	e.mesh.cols,e.mesh.rows = 3,3
	parent := FLAT_ITEM_NONE
	found := false
	for it in vs.items {
		if !it.selected { continue }
		if found && parent != it.parent_id { app_set_status(app,"Select artwork with a common parent"); return false }
		parent,found = it.parent_id,true
	}
	for &c in vs.curves {
		if !art_selected(&c) { continue }
		if found && parent != c.parent_id { app_set_status(app,"Select artwork with a common parent"); return false }
		parent,found = c.parent_id,true
	}
	curves: [dynamic]Draw_Curve
	if !found || warp_selected(vs) >= 0 || !warp_collect(vs,&e,true,&curves) {
		app_set_status(app,"Select free artwork or standalone text")
		return false
	}
	vs.next_item_id += 1
	e.owner = vs.next_item_id
	for &it in vs.items { if it.selected { it.parent_id = e.owner } }
	for &c in vs.curves { if art_selected(&c) { c.parent_id = e.owner } }
	append(&vs.items,Flat_Item{id=e.owner,parent_id=parent,kind=.Group,name_str_id=str_pool_intern(&vs.str_pool,"Warp Group")})
	vector_space_recompute_ids(vs)
	vs.warp = e
	app.draw = {tool=.Nodes,mode=1,layer=app.draw.layer,join=app.draw.join}
	app_set_status(app,"Edit  /  Auto    G move    R rotate    S scale    Tab normal")
	return warp_install(app,&e,curves[:])
}

warp_publish :: proc(app: ^App_State) -> bool {
	vs,j := &app.vector_space,app.warp_job
	if j == nil || !j.ready || j.preview || j.revision != vs.revision || vs.warp.owner != j.edit.owner { return false }
	defer warp_free(app)
	if len(j.output) == 0 {
		if idx := vector_space_find_by_id(vs,j.edit.owner); idx >= 0 {
			m: Warp_Mesh
			if warp_read(vs,&vs.items[idx],&m) && m.suspended != 0 { vs.warp = {}; app.draw.tool = .Off }
		}
		app_set_status(app,"Warp exceeded curve limits or collapsed a segment")
		return false
	}
	return warp_install(app,&j.edit,j.output)
}

warp_install :: proc(app: ^App_State,e: ^Warp_Edit,curves: []Draw_Curve) -> bool {
	vs := &app.vector_space
	idx := vector_space_find_by_id(vs,e.owner)
	if idx < 0 { return false }
	m := &e.mesh
	first := curves[0]
	m.a = rotate_vec2_cw_deg(first.a-e.origin,-e.angle)/e.scale
	m.b = rotate_vec2_cw_deg((first.kind == .Circle ? first.u : first.b)-e.origin,-e.angle)/e.scale
	m.count = u32(len(curves))
	vs.items[idx].token_str_id = warp_store(vs,m)
	// Replace in drawing order, retaining existing child IDs where possible.
	ids := make([dynamic]u32,context.temp_allocator)
	e.has_parts,e.other_art = false,false
	ni := 0
	for it in vs.items {
		if it.kind == .Part { e.has_parts = true }
		if it.parent_id == e.owner {
			append(&ids, it.id)
		} else {
			vs.items[ni] = it
			ni += 1
		}
	}
	resize(&vs.items, ni)
	at, nc := -1, 0
	for c in vs.curves {
		if c.parent_id == e.owner {
			if at < 0 { at = nc }
			append(&ids, c.id)
		} else {
			if c.group == 0 { e.other_art = true }
			vs.curves[nc] = c
			nc += 1
		}
	}
	if at < 0 { at = nc }
	resize(&vs.curves, nc + len(curves))
	for i := nc-1; i >= at; i -= 1 { vs.curves[i+len(curves)] = vs.curves[i] }
	for c, i in curves {
		if i >= len(ids) { vs.next_item_id += 1; append(&ids, vs.next_item_id) }
		ac := art_from_draw(c, ids[i], e.owner)
		art_set_selected(&ac, true)
		vs.curves[at+i] = ac
	}
	e.first, e.end = at, at + len(curves)
	vs.selected_item = ids[0]
	vs.warp = e^
	vector_space_recompute_ids(vs)
	return true
}

warp_unwrap :: proc(app: ^App_State) {
	vs := &app.vector_space
	idx := vector_space_find_by_id(vs,vs.warp.owner)
	if idx < 0 { return }
	g := vs.items[idx]
	for &it in vs.items { if it.parent_id == g.id { it.parent_id = g.parent_id } }
	for &c in vs.curves { if c.parent_id == g.id { c.parent_id = g.parent_id } }
	ordered_remove(&vs.items,idx)
	vs.warp = {}
	app.draw.tool = .Off
	vector_space_recompute_ids(vs)
}

warp_poll :: proc(app: ^App_State) {
	j := app.warp_job
	if j == nil || worker_pool_active_job(&app.pool) != .None { return }
	if j.revision != app.vector_space.revision || j.edit.owner != app.vector_space.warp.owner {
		warp_free(app)
		return
	}
	if !j.started {
		j.started = worker_pool_dispatch(&app.pool,{kind=.Custom,proc_fn=warp_worker,user_data=j})
		return
	}
	j.ready = true
	if j.preview {
		cache := &app.warp_cache
		delete(cache.samples,app.allocator)
		m := &j.edit.mesh
		cache^ = {samples=j.samples,source=m.source,bounds=m.bounds,hash=app.vector_space.str_pool.hashes[m.source-1],
		          cols=m.cols,rows=m.rows,generation=cache.generation+1,zoom=j.zoom}
		j.samples = nil
	}
	if j.pending {
		next := j.next
		warp_free(app)
		_ = warp_request(app,&next)
		return
	}
	if !j.preview { _ = app_execute_command(app,Cmd_Warp{action=.Publish}) }
	else { warp_free(app) }
}

warp_request :: proc(app: ^App_State,e: ^Warp_Edit,preview := false) -> bool {
	vs := &app.vector_space
	if old := app.warp_job; old != nil {
		if old.pending || !old.preview || old.edit.owner != e.owner || old.revision != vs.revision { return false }
		if preview { return true }
		if old.started && !old.ready {
			old.pending,old.next = true,e^
			return true
		}
		warp_free(app)
	}
	j := new(Warp_Job,app.allocator)
	j.edit,j.allocator,j.revision,j.preview = e^,app.allocator,vs.revision,preview
	j.zoom = f64(vs.zoom)*e.scale
	src := str_pool_get(&vs.str_pool,e.mesh.source)
	j.input = make([]Packed_Flat_Item,len(src)/size_of(Packed_Flat_Item),app.allocator)
	mem.copy(raw_data(j.input),raw_data(src),len(src))
	app.warp_job = j
	if app.headless {
		if app.pool.lane_count == 0 { warp_worker(j) }
		else if !worker_pool_dispatch_and_wait(&app.pool,{kind=.Custom,proc_fn=warp_worker,user_data=j}) { warp_free(app); return false }
		j.ready,j.started = true,true
		if preview { warp_poll(app); return true }
		return warp_publish(app)
	}
	warp_poll(app)
	return true
}

warp_execute :: proc(app: ^App_State,c: Cmd_Warp) -> bool {
	vs := &app.vector_space
	if c.action == .Publish { return warp_publish(app) }
	if c.action == .Create { return app.warp_job == nil && vs.warp.owner == 0 && warp_create(app) }
	if c.action == .Resume {
		idx := c.owner != 0 ? vector_space_find_by_id(vs,c.owner) : warp_selected(vs)
		if idx < 0 { idx = warp_suspended(vs) }
		if idx < 0 { return false }
		e := Warp_Edit{owner=vs.items[idx].id}
		if !warp_read(vs,&vs.items[idx],&e.mesh) || e.mesh.suspended == 0 { return false }
		e.origin,e.angle,e.scale = e.mesh.origin,e.mesh.angle,e.mesh.scale
		if !(e.scale > 0) || !warp_collect(vs,&e,false) { return false }
		vs.warp = e
		app.draw.tool = .Nodes
		return warp_request(app,&e)
	}
	if c.owner != 0 && vs.warp.owner != c.owner {
		if !warp_enter(app,vector_space_find_by_id(vs,c.owner)) { return false }
	} else if vs.warp.owner == 0 && !warp_enter(app,warp_selected(vs)) { return false }
	e := vs.warp
	switch c.action {
	case .Create,.Publish,.Resume: return false
	case .Enter: return true
	case .Apply: warp_unwrap(app); return true
	case .Source,.Remove: return warp_originals(app,c.action == .Remove)
	case .Reset: e.mesh.delta = {}
	case .Resize:
		if c.cols < 2 || c.cols > 16 || c.rows < 2 || c.rows > 16 { return false }
		e.mesh.cols,e.mesh.rows = u32(c.cols),u32(c.rows)
		e.selected,e.mesh.delta = {},{}
		for i in 0 ..< warp_count(&e.mesh) {
			p := warp_rest(&e.mesh,i)
			e.mesh.delta[i] = warp_eval(&vs.warp.mesh,p)-p
		}
		app_set_status(app,"Resampled lattice. Changing resolution can alter the warp.")
	}
	if warp_folded(&e.mesh) { app_set_status(app,"This resolution folds the lattice"); return false }
	return warp_request(app,&e)
}

// Sample both triangle orientations in each cell to flag local inversions.
// Global overlap and folds smaller than the sample spacing can still exist.
warp_folded :: proc(m: ^Warp_Mesh,steps := 4) -> bool {
	w,h := steps*int(m.cols-1),steps*int(m.rows-1)
	prev: [61]Vec2_f64
	for y in 0 ..= h {
		left,upper: Vec2_f64
		for x in 0 ..= w {
			uv := Vec2_f64{f64(x)/f64(w),f64(y)/f64(h)}
			p := warp_eval(m,m.bounds.min+uv*(m.bounds.max-m.bounds.min))
			if x > 0 && y > 0 {
				if !(draw_cross(prev[x]-upper,left-upper) > 0 && draw_cross(p-left,p-prev[x]) > 0) { return true }
			}
			upper,prev[x],left = prev[x],p,p
		}
	}
	return false
}

// A lattice isoline through a row or column is itself a Catmull-Rom
// spline. Convert its tangents to cubic handles once per displayed cell.
warp_edge :: proc(e: ^Warp_Edit,i,step: int) -> Draw_Curve {
	w := int(e.mesh.cols)
	a,b := warp_control(e,i),warp_control(e,i+step)
	prev,next := 2*a-b,2*b-a
	if i >= step && (step != 1 || i%w != 0) { prev = warp_control(e,i-step) }
	if i+2*step < warp_count(&e.mesh) && (step != 1 || (i+2)%w != 0) { next = warp_control(e,i+2*step) }
	return {kind=.Cubic,a=a,b=b,u=a+(b-prev)/6,v=b-(next-a)/6}
}

warp_select_edge :: proc(e: ^Warp_Edit,c: Cmd_Draw,zoom: f32) -> bool {
	w,n := int(e.mesh.cols),warp_count(&e.mesh)
	best := 8.0/f64(max(zoom,0.01))
	first,stride := -1,0
	for i in 0 ..< n {
		for step in ([2]int{1,w}) {
			if i+step >= n || step == 1 && (i+1)%w == 0 { continue }
			edge := warp_edge(e,i,step)
			d := draw_len(c.p-draw_eval(edge,draw_near(edge,c.p)))
			if d < best { best,first,stride = d,i,step }
		}
	}
	if first < 0 { return false }
	if !c.additive && !c.subtract { e.selected = {} }
	for i in 0 ..< n {
		if stride == 1 ? i/w == first/w : i%w == first%w { e.selected[i] = !c.subtract }
	}
	return true
}

warp_hit :: proc(e: ^Warp_Edit,p: Vec2_f64,zoom: f32) -> int {
	best := 9.0/f64(max(zoom,0.01))
	hit := -1
	for i in 0 ..< warp_count(&e.mesh) {
		if d := draw_len(warp_control(e,i)-p); d < best { best,hit = d,i }
	}
	return hit
}

warp_draw_command :: proc(app: ^App_State,c: Cmd_Draw) -> bool {
	vs := &app.vector_space
	e := &vs.warp
	n := warp_count(&e.mesh)
	#partial switch c.action {
	case .Tool:
		if c.tool != .Off && c.tool != .Nodes { return false }
		if c.tool == .Off { app.inspector_edit.field = .None; e^ = {}; app.draw.tool = .Off; app_set_status(app,"Arrange / Normal") }
		else { e.selected = {} }
	case .Select: e.selected = {}
	case .Connected:
		return warp_select_edge(e,c,vs.zoom)
	case .Point:
		hit := warp_hit(e,c.p,vs.zoom)
		if hit < 0 && c.mode == 1 { return false }
		if hit >= 0 && c.mode == 1 && e.selected[hit] { return true }
		if !c.additive && !c.subtract { e.selected = {} }
		if hit >= 0 { e.selected[hit] = !c.subtract && (!c.additive || !e.selected[hit] || c.mode == 1) }
	case .All,.Box:
		if !c.additive && !c.subtract { e.selected = {} }
		for i in 0 ..< n {
			p := warp_control(e,i)
			if c.action == .All || p.x >= c.p.x && p.y >= c.p.y && p.x <= c.drag.x && p.y <= c.drag.y { e.selected[i] = !c.subtract }
		}
	case .Transform:
		next := e^
		warp_move(&next,c)
		if next.mesh == e.mesh { return false }
		if warp_folded(&next.mesh) { app_set_status(app,"Warp folds over itself. Move the controls farther apart."); return false }
		ok := warp_request(app,&next)
		app.draw.changed = ok && app.headless
		return ok
	case:
		app_set_status(app,"Finish Warp with Tab before using another tool")
		return false
	}
	return true
}

warp_script :: proc(app: ^App_State,args: []string) -> bool {
	if len(args) < 1 { return false }
	c := Cmd_Warp{}
	switch args[0] {
	case "create": c.action = .Create
	case "select":
		if len(args) != 2 { return false }
		i,ok := strconv.parse_int(args[1])
		e := &app.vector_space.warp
		if !ok || i < 0 || i >= warp_count(&e.mesh) { return false }
		return app_execute_command(app,Cmd_Draw{action=.Point,p=warp_control(e,i)})
	case "enter": c.action = .Enter
	case "reset": c.action = .Reset
	case "source": c.action = .Source
	case "resume": c.action = .Resume
	case "apply": c.action = .Apply
	case "remove": c.action = .Remove
	case "resize":
		if len(args) != 3 { return false }
		x,ok := strconv.parse_int(args[1])
		y,valid := strconv.parse_int(args[2])
		if !ok || !valid { return false }
		c = {action=.Resize,cols=x,rows=y}
	case "expect":
		if len(args) != 4 { return false }
		i,ok := strconv.parse_int(args[1])
		x,xok := strconv.parse_f64(args[2])
		y,yok := strconv.parse_f64(args[3])
		e := &app.vector_space.warp
		return ok && xok && yok && i >= 0 && i < warp_count(&e.mesh) && draw_len(warp_control(e,i)-{x,y}) < 1e-7
	case: return false
	}
	return app_execute_command(app,c)
}

@(test)
warp_edit_handles_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	for i in 0 ..< 130 {
		a := Vec2_f64{10,10+f64(i)}
		vs.next_item_id += 1
		append(&vs.curves,art_from_draw({a=a,b=a+{100,0},selected=i < 129},vs.next_item_id))
	}
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Create}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Off}))
	testing.expect(t,app_execute_command(&app,Cmd_Clear_Selection{}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,vs.warp.owner == 0)
	art := draw_collect(vs)
	i,_ := draw_edit_hit(art[:],{10,10},10,1)
	testing.expect(t,i == -1)
	ui_begin_frame(&app.ui,{viewport_w=800,viewport_h=600})
	vr := Rect{0,0,800,600}
	before := app.ui.draw_list.count
	draw_curve_ui(&app,vr,art[0])
	testing.expect(t,app.ui.draw_list.count == before+1)
	draw_curve_ui(&app,vr,art[129])
	testing.expect(t,app.ui.draw_list.count == before+4)
}

@(test)
warp_preview_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	count :: #config(WARP_ITEMS,10000)
	vs.zoom = 1
	for i in 0 ..< count {
		a := Vec2_f64{f64(i%1000),f64(i/1000)*5}
		vs.next_item_id += 1
		append(&vs.curves,art_from_draw({a=a,b=a+{0.8,0.4},selected=true},vs.next_item_id))
	}
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Create}))
	vr := Rect{0,0,1100,600}
	ui_begin_frame(&app.ui,{viewport_w=1100,viewport_h=600})
	if !render_init_headless(&app.renderer,1100,600,&app.ui.font) { testing.expect(t,false); return }
	dl := &app.ui.draw_list
	params := Render_Scene_Params{ui_draw_list=dl}
	for n in ([2]int{3,16}) {
		if n == 16 { testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Resize,cols=n,rows=n})) }
		vs.warp.selected[(n/2)*n+n/2] = true
		app.draw.preview = {action=.Transform,scale=1}
		cpu: f64
		for i in 0 ..< 9 {
			dl.count = 0
			app.draw.preview.drag.y = f64(i)*0.1
			start := timer_start()
			warp_canvas(&app,vr)
			if i > 0 { cpu += timer_elapsed_ms(start) }
			testing.expect(t,dl.warp != nil && len(dl.strokes) >= count)
			render_draw_frame(&app.renderer,&params)
			if i > 0 { testing.expect(t,app.renderer.profile.stroke_bytes == 0) }
			free_all(context.temp_allocator)
		}
		fmt.printf("Warp %dx%d, %d curves, %d samples, warm CPU %.3f ms/frame\n",n,n,count,len(dl.strokes),cpu/8)
		app.draw.preview = {}
	}
}

@(test)
warp_async_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw({a={10,40},b={110,40},selected=true},vs.next_item_id))
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Create}))
	app.headless = false
	old := app.undo_cursor
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={60,40}}))
	app_inspector_begin_edit(&app,.Pos_Y,vs.warp.owner,"40.000")
	ui_text_input_set(&app.inspector_edit.input,"$+5")
	cmd := app_inspector_command(&app)
	app.inspector_edit.field = .None
	testing.expect(t,warp_request(&app,&vs.warp,true))
	testing.expect(t,app_execute_command(&app,cmd))
	testing.expect(t,app.undo_cursor == old)
	for _ in 0 ..< 2 {
		worker_pool_wait_idle(&app.pool)
		warp_poll(&app)
	}
	testing.expect(t,app.warp_job == nil && len(app.warp_cache.samples) > 0)
	testing.expect(t,app.undo_cursor == old+1)
	testing.expect(t,draw_len(warp_control(&vs.warp,4)-{60,45}) < 1e-9)
	testing.expect(t,!app_execute_command(&app,Cmd_Draw{action=.Transform,scale=1,drag={0,30}}))
	testing.expect(t,app.undo_cursor == old+1)
	app.headless = true
}

@(test)
warp_curve_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	e := Warp_Edit{scale=1}
	e.mesh.bounds,e.mesh.cols,e.mesh.rows = {{-10,-10},{10,10}},3,3
	e.mesh.delta[4] = {2,1}
	for c in ([3]Draw_Curve{
		{kind=.Circle,a={9,0},b={9,0},v={2*math.PI,0}},
		{kind=.Arc,a={9,0},b={0,9},v={math.PI*0.5,0}},
		{kind=.Cubic,a={-9,-9},u={-6,9},v={6,-9},b={9,9}},
	}) {
		out := make([dynamic]Draw_Curve,context.temp_allocator)
		testing.expect(t,warp_fit(&e,c,0,1,warp_eval(&e.mesh,c.a),warp_eval(&e.mesh,c.b),0,&out))
		for i in 1 ..< len(out) { testing.expect(t,out[i-1].b == out[i].a) }
		if c.kind == .Circle { testing.expect(t,out[0].a == out[len(out)-1].b) }
		for i in 0 ..= 128 {
			p := warp_source_point(&e,c,f64(i)/128)
			best := f64(1e30)
			for r in out { best = min(best,draw_len(p-draw_eval(r,draw_near(r,p)))) }
			testing.expect(t,best <= 0.01)
		}
	}
}

@(test)
warp_affine_test :: proc(t: ^testing.T) {
	m := Warp_Mesh{}
	m.bounds,m.cols,m.rows = {{-2,-3},{8,5}},3,5
	for i in 0 ..< warp_count(&m) {
		p := warp_rest(&m,i)
		testing.expect(t,warp_eval(&m,p) == p)
	}
	for i in 0 ..< warp_count(&m) {
		p := warp_rest(&m,i)
		m.delta[i] = {p.y*2+3,-p.x+1}
	}
	for i in 0 ..= 100 {
		p := Vec2_f64{-2+f64(i)*0.1,5-f64(i)*0.08}
		testing.expect(t,draw_len(warp_eval(&m,p)-p-Vec2_f64{p.y*2+3,-p.x+1}) < 1e-10)
	}
}

@(test)
warp_mirror_and_edit_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw({a={10,40},b={110,40},selected=true},vs.next_item_id))
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Create}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={60,40}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,drag={0,5},scale=1}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Off}))
	// Mirror across vertical axis x = 150 -> mirrored warp center should be at (240, 45).
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Mirror}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Mode,mode=2}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={150,0},free=true}))
	testing.expect(t,vs.warp_group_count == 2)
	testing.expect(t,warp_verify(vs))
	// Enter general Edit mode on the newly selected mirrored warp group and verify its center control.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,vs.warp.owner != 0)
	testing.expect(t,draw_len(warp_control(&vs.warp,4)-{240,45}) < 1e-6)
	// Edit the mirrored warp lattice directly.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={240,45}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,drag={0,2},scale=1}))
	testing.expect(t,draw_len(warp_control(&vs.warp,4)-{240,47}) < 1e-6)
	testing.expect(t,warp_verify(vs))
	// Mirror across a diagonal 2-point axis as well.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Mirror}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Mode,mode=1}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={0,0},free=true}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={100,100},free=true}))
	testing.expect(t,vs.warp_group_count == 3)
	testing.expect(t,warp_verify(vs))
	// Remove warp on the diagonal mirror and verify original mirrored line is restored.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Remove}))
	testing.expect(t,vs.warp_group_count == 2)
	testing.expect(t,warp_verify(vs))
}

@(test)
warp_unified_edit_and_visual_controls_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	vs.zoom = 2
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw({a={10,40},b={110,40},selected=true},vs.next_item_id))
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw({a={10,80},b={110,80},selected=false},vs.next_item_id))
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Create}))
	vr := Rect{0,0,800,600}
	// Visual '+' button for columns should resize 3x3 -> 4x3.
	layout := warp_controls_layout(vs,vr,&vs.warp)
	testing.expect(t,layout.valid)
	hit,ok := warp_visual_hit(&app,vr,rect_center(layout.col_plus))
	testing.expect(t,ok && hit.action == .Resize && hit.cols == 4 && hit.rows == 3)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=hit.action,owner=hit.owner,cols=hit.cols,rows=hit.rows}))
	testing.expect(t,vs.warp.mesh.cols == 4 && vs.warp.mesh.rows == 3)
	// Visual '+' button for rows should resize 4x3 -> 4x4.
	layout = warp_controls_layout(vs,vr,&vs.warp)
	hit,ok = warp_visual_hit(&app,vr,rect_center(layout.row_plus))
	testing.expect(t,ok && hit.action == .Resize && hit.cols == 4 && hit.rows == 4)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=hit.action,owner=hit.owner,cols=hit.cols,rows=hit.rows}))
	testing.expect(t,vs.warp.mesh.cols == 4 && vs.warp.mesh.rows == 4)
	// Seamless edit of ordinary line without leaving Edit mode.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,80}}))
	testing.expect(t,vs.warp.owner == 0)
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,drag={0,5},scale=1}))
	// Double-click inside warp group enters Edit Source while staying in Edit mode.
	testing.expect(t,warp_double_click(&app,vr,vector_mm_to_screen(vs,vr,{60,40})))
	_ = app_drain_commands(&app)
	testing.expect(t,warp_suspended(vs) >= 0 && app.draw.tool == .Nodes)
	// Double-click outside resumes the warp.
	testing.expect(t,warp_double_click(&app,vr,vector_mm_to_screen(vs,vr,{300,300})))
	_ = app_drain_commands(&app)
	testing.expect(t,warp_suspended(vs) < 0 && vs.warp.owner != 0)
	// Switching directly to another tool works without pressing Tab first.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Line}))
	testing.expect(t,app.draw.tool == .Line && vs.warp.owner == 0)
}

@(test)
mirror_unique_curve_edit_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	vs := &app.vector_space
	for i in 0 ..< 130 {
		a := Vec2_f64{10,10+f64(i)*2}
		vs.next_item_id += 1
		append(&vs.curves,art_from_draw({a=a,b=a+{20,0},selected=i == 0},vs.next_item_id))
	}
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw({kind=.Arc,a={60,20},b={70,30},u={60,30},v={math.PI*0.5,0},selected=true},vs.next_item_id))
	vs.next_item_id += 1
	append(&vs.curves,art_from_draw({kind=.Circle,a={90,20},b={90,20},u={80,20},v={2*math.PI,0},selected=true},vs.next_item_id))
	vector_space_recompute_ids(vs)
	app_push_undo_snapshot(&app,true)
	// Mirror the selected curves and edit them, then undo/redo and edit again.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Mirror}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Mode,mode=2}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={120,0},free=true}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,drag={5,5},scale=1}))
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,app_execute_command(&app,Cmd_Undo{}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p={10,10}}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Transform,drag={2,0},scale=1}))
}

@(test)
warp_move_perf_test :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App_State
	testing.expect(t,app_init(&app,true,0,nil,nil,".build/out",context.allocator))
	defer app_destroy(&app)
	testing.expect(t,app_execute_command(&app,Cmd_Load_Sample{name="cabinet_v1"}))
	vs := &app.vector_space
	vs.zoom = 1
	for i in 0 ..< 10000 {
		a := Vec2_f64{f64(i%100)*5,f64(i/100)*5}
		vs.next_item_id += 1
		append(&vs.curves,art_from_draw({a=a,b=a+{3,1},selected=i < 1000},vs.next_item_id))
	}
	vector_space_recompute_ids(vs)
	testing.expect(t,app_execute_command(&app,Cmd_Warp{action=.Create}))
	vr := Rect{0,0,1100,600}
	app.ui.has_vector_rect,app.ui.vector_rect = true,vr
	ui_begin_frame(&app.ui,{viewport_w=1100,viewport_h=600})
	testing.expect(t,render_init_headless(&app.renderer,1100,600,&app.ui.font))
	// 1. Moving a warp control point over a loaded CAD model (with draw_snap active).
	vs.warp.selected[4] = true
	app_begin_vector_transform(&app,{300,300})
	t0 := timer_start()
	for i in 0 ..< 20 {
		app.ui.draw_list.count = 0
		app_update_vector_transform(&app,{300+f32(i)*2,300+f32(i)},false,false)
		draw_canvas(&app,vr)
		free_all(context.temp_allocator)
	}
	warp_ctrl_ms := timer_elapsed_ms(t0)/20
	app_cancel_vector_transform(&app)
	// 2. Moving ordinary artwork in Normal mode while a Warp Group exists.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Off}))
	vector_space_clear_selection(vs)
	art_set_selected(&vs.curves[len(vs.curves)-1], true)
	vs.selected_item = vs.curves[len(vs.curves)-1].id
	app_begin_vector_transform(&app,{300,300})
	app.ui.draw_list.count = 0
	draw_canvas(&app,vr)
	t1 := timer_start()
	for i in 0 ..< 20 {
		app.ui.draw_list.count = 0
		app_update_vector_transform(&app,{300+f32(i)*2,300+f32(i)},false,false)
		draw_canvas(&app,vr)
		free_all(context.temp_allocator)
	}
	normal_art_ms := timer_elapsed_ms(t1)/20
	app_cancel_vector_transform(&app)
	// 3. Moving ordinary artwork in Edit mode while a Warp Group exists.
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Tool,tool=.Nodes}))
	testing.expect(t,app_execute_command(&app,Cmd_Draw{action=.Point,p=vs.curves[len(vs.curves)-1].a}))
	app_begin_vector_transform(&app,{300,300})
	app.draw.dragging = true
	app.ui.draw_list.count = 0
	draw_canvas(&app,vr)
	t2 := timer_start()
	for i in 0 ..< 20 {
		app.ui.draw_list.count = 0
		app_update_vector_transform(&app,{300+f32(i)*2,300+f32(i)},false,false)
		draw_canvas(&app,vr)
		free_all(context.temp_allocator)
	}
	edit_art_ms := timer_elapsed_ms(t2)/20
	app_cancel_vector_transform(&app)
	fmt.printf("Move perf (10k curves + cabinet_v1 + warp): warp_ctrl=%.3f ms, normal_art=%.3f ms, edit_art=%.3f ms\n",warp_ctrl_ms,normal_art_ms,edit_art_ms)
	testing.expect(t,warp_ctrl_ms < 4.0)
	testing.expect(t,normal_art_ms < 4.0)
	testing.expect(t,edit_art_ms < 4.0)
}

warp_canvas :: proc(app: ^App_State,vr: Rect) {
	vs,ui := &app.vector_space,&app.ui
	e := vs.warp
	if j := app.warp_job; j != nil && !j.preview { e = j.edit }
	else if j != nil && j.pending { e = j.next }
	else if app.draw.preview.action == .Transform { warp_move(&e,app.draw.preview) }
	moving := app.draw.preview.action == .Transform || app.warp_job != nil && (!app.warp_job.preview || app.warp_job.pending)
	if !moving {
		pieces := path_display(vs)
		draw_fills(app,vr,pieces)
		for piece in pieces {
			if piece.origin == piece.target { continue }
			draw_curve_ui(app,vr,piece.curve,true,true,{},arrange_layer_color(piece.curve.layer))
		}
	}
	preview := warp_bind(app,&e,vr)
	if !preview || e.other_art {
		vmin := vector_screen_to_mm(vs,vr,{vr.x0,vr.y0})
		vmax := vector_screen_to_mm(vs,vr,{vr.x1,vr.y1})
		for k := 0; k < len(vs.curves); k += 1 {
			if preview && k == e.first && e.end > k && e.end <= len(vs.curves) && vs.curves[k].parent_id == e.owner {
				k = e.end-1
				continue
			}
			ac := &vs.curves[k]
			if ac.group != 0 || preview && ac.parent_id == e.owner { continue }
			c := art_to_draw(ac)
			b := draw_bounds(c)
			if b.max.x < vmin.x || b.min.x > vmax.x || b.max.y < vmin.y || b.min.y > vmax.y { continue }
			draw_curve_ui(app,vr,c,true,false,{},arrange_layer_color(c.layer))
		}
	}
	if vs.warp_group_count > 1 {
		for i in vs.warp_groups {
			if vs.items[i].warp_first == 0 || vs.items[i].id == e.owner { continue }
			other: Warp_Edit
			if warp_pose(vs,i,&other) { warp_draw_lattice(app,vr,&other,false) }
		}
	}
	warp_draw_lattice(app,vr,&e,app.draw.preview.action == .Transform && warp_folded(&e.mesh,2))
	if app.draw.snapped { draw_marker(ui,vr,vector_mm_to_screen(vs,vr,app.draw.snap_point),pack_rgba8(60,255,186,255)) }
}

Warp_Visual_Hit :: struct {
	action: Warp_Action,
	owner: u32,
	cols,rows: int,
}

Warp_Controls_Rects :: struct {
	col_pill,col_minus,col_plus: Rect,
	row_pill,row_minus,row_plus: Rect,
	bounds: Rect,
	valid: bool,
}

warp_controls_layout :: proc(vs: ^Vector_Space_State,vr: Rect,e: ^Warp_Edit) -> Warp_Controls_Rects {
	out: Warp_Controls_Rects
	n := warp_count(&e.mesh)
	if n == 0 { return out }
	lo := Vec2{1e30,1e30}
	hi := Vec2{-1e30,-1e30}
	for i in 0 ..< n {
		p := vector_mm_to_screen(vs,vr,warp_control(e,i))
		lo.x,lo.y = min(lo.x,p.x),min(lo.y,p.y)
		hi.x,hi.y = max(hi.x,p.x),max(hi.y,p.y)
	}
	if hi.x < vr.x0 || lo.x > vr.x1 || hi.y < vr.y0 || lo.y > vr.y1 { return out }
	out.bounds = {lo.x,lo.y,hi.x,hi.y}
	btn :: f32(18)
	mid :: f32(22)
	span := btn*2+mid
	cx := math.round(clamp_f32((lo.x+hi.x)*0.5,vr.x0+span*0.5+6,vr.x1-span*0.5-6))
	cy := math.round(lo.y-22)
	if cy < vr.y0+14 { cy = math.round(clamp_f32(hi.y+22,vr.y0+14,vr.y1-14)) }
	out.col_pill = {cx-span*0.5,cy-btn*0.5,cx+span*0.5,cy+btn*0.5}
	out.col_minus = {out.col_pill.x0,out.col_pill.y0,out.col_pill.x0+btn,out.col_pill.y1}
	out.col_plus = {out.col_pill.x1-btn,out.col_pill.y0,out.col_pill.x1,out.col_pill.y1}
	rx := math.round(hi.x+22)
	if rx > vr.x1-14 { rx = math.round(clamp_f32(lo.x-22,vr.x0+14,vr.x1-14)) }
	ry := math.round(clamp_f32((lo.y+hi.y)*0.5,vr.y0+span*0.5+6,vr.y1-span*0.5-6))
	out.row_pill = {rx-btn*0.5,ry-span*0.5,rx+btn*0.5,ry+span*0.5}
	out.row_minus = {out.row_pill.x0,out.row_pill.y0,out.row_pill.x1,out.row_pill.y0+btn}
	out.row_plus = {out.row_pill.x0,out.row_pill.y1-btn,out.row_pill.x1,out.row_pill.y1}
	out.valid = true
	return out
}

warp_controls_visible :: proc(app: ^App_State,vr: Rect,e: ^Warp_Edit) -> bool {
	vs := &app.vector_space
	if vs.warp.owner == e.owner || vs.warp_group_count == 1 { return true }
	layout := warp_controls_layout(vs,vr,e)
	if !layout.valid { return false }
	m := app.ui.input.mouse_pos
	pad := f32(48)
	return m.x >= layout.bounds.x0-pad && m.x <= layout.bounds.x1+pad &&
	       m.y >= layout.bounds.y0-pad && m.y <= layout.bounds.y1+pad
}

warp_suspended_pill :: proc(vs: ^Vector_Space_State,vr: Rect,owner: u32) -> (box,pill: Rect,ok: bool) {
	lo := Vec2{1e30,1e30}
	hi := Vec2{-1e30,-1e30}
	for &it in vs.items {
		if it.parent_id != owner { continue }
		b,valid := flat_item_world_bbox_mm(vs,&it)
		if !valid { continue }
		p0 := vector_mm_to_screen(vs,vr,b.min)
		p1 := vector_mm_to_screen(vs,vr,b.max)
		lo.x,lo.y = min(lo.x,p0.x,p1.x),min(lo.y,p0.y,p1.y)
		hi.x,hi.y = max(hi.x,p0.x,p1.x),max(hi.y,p0.y,p1.y)
		ok = true
	}
	for &ac in vs.curves {
		if ac.parent_id != owner { continue }
		b, valid := art_curve_world_bounds(vs, &ac)
		if !valid { continue }
		p0 := vector_mm_to_screen(vs,vr,b.min)
		p1 := vector_mm_to_screen(vs,vr,b.max)
		lo.x,lo.y = min(lo.x,p0.x,p1.x),min(lo.y,p0.y,p1.y)
		hi.x,hi.y = max(hi.x,p0.x,p1.x),max(hi.y,p0.y,p1.y)
		ok = true
	}
	if !ok { return }
	box = {math.round(lo.x)-6,math.round(lo.y)-6,math.round(hi.x)+6,math.round(hi.y)+6}
	w,h := f32(54),f32(20)
	cx := math.round(clamp_f32((box.x0+box.x1)*0.5,vr.x0+w*0.5+6,vr.x1-w*0.5-6))
	cy := math.round(box.y0-16)
	if cy < vr.y0+14 { cy = math.round(clamp_f32(box.y1+16,vr.y0+14,vr.y1-14)) }
	pill = {cx-w*0.5,cy-h*0.5,cx+w*0.5,cy+h*0.5}
	return
}

warp_draw_pill_glyph :: proc(ui: ^UI_State,vr,r: Rect,text: string,enabled,hot: bool) {
	amber := pack_rgba8(255,190,80,255)
	if hot && enabled {
		ui_push_quad(&ui.draw_list,{rect={r.x0+1,r.y0+1,r.x1-1,r.y1-1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=pack_rgba8(255,190,80,55)})
	}
	ink := !enabled ? pack_rgba8(120,124,132,160) : (hot ? pack_rgba8(255,235,190,255) : amber)
	tw := ui_measure_text(&ui.font,text).x
	tx := math.round((r.x0+r.x1-tw)*0.5)
	ty := math.round((r.y0+r.y1-ui.font_size)*0.5)
	ui_emit_text(ui,text,{tx,ty},ink,vr)
}

warp_draw_controls :: proc(app: ^App_State,vr: Rect,e: ^Warp_Edit) {
	vs,ui := &app.vector_space,&app.ui
	layout := warp_controls_layout(vs,vr,e)
	if !layout.valid { return }
	bg := pack_rgba8(24,26,32,230)
	border := pack_rgba8(255,190,80,190)
	muted := pack_rgba8(215,220,228,230)
	m := ui.input.mouse_pos
	hover := rect_contains(vr,m) && !ui.mouse_over_ui
	// Columns pill: [ - | cols | + ]
	ui_push_quad(&ui.draw_list,{rect={layout.col_pill.x0,layout.col_pill.y0,layout.col_pill.x1,layout.col_pill.y1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=bg,border_color=border,flags_border=16<<16})
	warp_draw_pill_glyph(ui,vr,layout.col_minus,"-",e.mesh.cols > 2,hover && rect_contains(layout.col_minus,m))
	warp_draw_pill_glyph(ui,vr,layout.col_plus,"+",e.mesh.cols < 16,hover && rect_contains(layout.col_plus,m))
	col_txt := fmt.tprintf("%d",e.mesh.cols)
	ctw := ui_measure_text(&ui.font,col_txt).x
	ui_emit_text(ui,col_txt,{math.round((layout.col_pill.x0+layout.col_pill.x1-ctw)*0.5),math.round((layout.col_pill.y0+layout.col_pill.y1-ui.font_size)*0.5)},muted,vr)
	// Rows pill: [ - / rows / + ]
	ui_push_quad(&ui.draw_list,{rect={layout.row_pill.x0,layout.row_pill.y0,layout.row_pill.x1,layout.row_pill.y1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=bg,border_color=border,flags_border=16<<16})
	warp_draw_pill_glyph(ui,vr,layout.row_minus,"-",e.mesh.rows > 2,hover && rect_contains(layout.row_minus,m))
	warp_draw_pill_glyph(ui,vr,layout.row_plus,"+",e.mesh.rows < 16,hover && rect_contains(layout.row_plus,m))
	row_txt := fmt.tprintf("%d",e.mesh.rows)
	rtw := ui_measure_text(&ui.font,row_txt).x
	ui_emit_text(ui,row_txt,{math.round((layout.row_pill.x0+layout.row_pill.x1-rtw)*0.5),math.round((layout.row_pill.y0+layout.row_pill.y1-ui.font_size)*0.5)},muted,vr)
}

warp_draw_suspended :: proc(app: ^App_State,vr: Rect,owner: u32) {
	vs,ui := &app.vector_space,&app.ui
	box,pill,ok := warp_suspended_pill(vs,vr,owner)
	if !ok { return }
	amber := pack_rgba8(255,190,80,180)
	ui_push_quad(&ui.draw_list,{rect={box.x0,box.y0,box.x1,box.y1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},border_color=amber,flags_border=16<<16})
	m := ui.input.mouse_pos
	hot := rect_contains(vr,m) && !ui.mouse_over_ui && rect_contains(pill,m)
	bg := hot ? pack_rgba8(62,48,24,240) : pack_rgba8(24,26,32,235)
	ui_push_quad(&ui.draw_list,{rect={pill.x0,pill.y0,pill.x1,pill.y1},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},color=bg,border_color=pack_rgba8(255,190,80,220),flags_border=16<<16})
	warp_draw_pill_glyph(ui,vr,pill,"Done",true,hot)
}

warp_visual_hit :: proc(app: ^App_State,vr: Rect,mouse_pos: Vec2) -> (hit: Warp_Visual_Hit,ok: bool) {
	vs := &app.vector_space
	if vs.warp_group_count == 0 || app.vec_transform_active || app.ui.box_select.active { return }
	for i in vs.warp_groups {
		g := &vs.items[i]
		if g.warp_first == 0 {
			if warp_is_suspended(vs,g) {
				_,pill,valid := warp_suspended_pill(vs,vr,g.id)
				if valid && rect_contains(pill,mouse_pos) {
					return {action=.Resume,owner=g.id},true
				}
			}
			continue
		}
		if app.draw.tool != .Nodes { continue }
		e: Warp_Edit
		if g.id == vs.warp.owner { e = vs.warp }
		else if !warp_pose(vs,i,&e) { continue }
		if !warp_controls_visible(app,vr,&e) { continue }
		layout := warp_controls_layout(vs,vr,&e)
		if !layout.valid { continue }
		cols,rows := int(e.mesh.cols),int(e.mesh.rows)
		if rect_contains(layout.col_minus,mouse_pos) { return {action=.Resize,owner=g.id,cols=max(2,cols-1),rows=rows},true }
		if rect_contains(layout.col_plus,mouse_pos) { return {action=.Resize,owner=g.id,cols=min(16,cols+1),rows=rows},true }
		if rect_contains(layout.row_minus,mouse_pos) { return {action=.Resize,owner=g.id,cols=cols,rows=max(2,rows-1)},true }
		if rect_contains(layout.row_plus,mouse_pos) { return {action=.Resize,owner=g.id,cols=cols,rows=min(16,rows+1)},true }
	}
	return
}

warp_hit_group :: proc(vs: ^Vector_Space_State,p: Vec2_f64) -> u32 {
	if vs.warp_group_count == 0 { return 0 }
	best := 8.0/f64(max(vs.zoom,0.01))
	hit_owner := u32(0)
	for &ac in vs.curves {
		if !art_warp_output(&ac) { continue }
		c := art_to_draw(&ac)
		b := draw_bounds(c)
		if p.x < b.min.x-best || p.x > b.max.x+best || p.y < b.min.y-best || p.y > b.max.y+best { continue }
		if d := draw_len(draw_eval(c,draw_near(c,p))-p); d <= best {
			best,hit_owner = d,ac.parent_id
		}
	}
	if hit_owner != 0 { return hit_owner }
	// Also allow double-clicking inside a live lattice's interior.
	for i in vs.warp_groups {
		g := &vs.items[i]
		if g.warp_first == 0 { continue }
		e: Warp_Edit
		if !warp_pose(vs,i,&e) { continue }
		if warp_hit(&e,p,vs.zoom) >= 0 { continue }
		b: BBox2_f64
		init := false
		for k in 0 ..< warp_count(&e.mesh) {
			bbox2_expand_point(&b,warp_control(&e,k),&init)
		}
		if init && p.x >= b.min.x && p.x <= b.max.x && p.y >= b.min.y && p.y <= b.max.y {
			return g.id
		}
	}
	return 0
}

warp_double_click :: proc(app: ^App_State,vr: Rect,mouse_pos: Vec2) -> bool {
	vs := &app.vector_space
	if vs.warp_group_count == 0 { return false }
	if _,over := warp_visual_hit(app,vr,mouse_pos); over { return true }
	p := vector_screen_to_mm(vs,vr,mouse_pos)
	// If a warp group is currently editing its source, double-clicking outside it resumes the warp.
	if s_idx := warp_suspended(vs); s_idx >= 0 {
		owner := vs.items[s_idx].id
		tol := 8.0/f64(max(vs.zoom,0.01))
		on_child := false
		for &it in vs.items {
			if it.parent_id != owner { continue }
			if it.kind == .Label {
				if b,ok := flat_item_world_bbox_mm(vs,&it); ok && p.x >= b.min.x-tol && p.x <= b.max.x+tol && p.y >= b.min.y-tol && p.y <= b.max.y+tol {
					on_child = true; break
				}
			}
		}
		if !on_child {
			for &ac in vs.curves {
				if ac.parent_id != owner { continue }
				c := art_to_draw(&ac)
				if draw_len(draw_eval(c,draw_near(c,p))-p) <= tol { on_child = true; break }
			}
		}
		if !on_child {
			app_push_command(app,Cmd_Warp{action=.Resume,owner=owner})
			return true
		}
		return false
	}
	// Do not enter source mode if the user double-clicked a lattice control point.
	if app.draw.tool == .Nodes {
		for i in vs.warp_groups {
			if vs.items[i].warp_first == 0 { continue }
			e: Warp_Edit
			if warp_pose(vs,i,&e) && warp_hit(&e,p,vs.zoom) >= 0 { return false }
		}
	}
	if owner := warp_hit_group(vs,p); owner != 0 {
		app_push_command(app,Cmd_Warp{action=.Source,owner=owner})
		return true
	}
	return false
}

warp_draw_lattice :: proc(app: ^App_State,vr: Rect,e: ^Warp_Edit,fold: bool) {
	vs,ui := &app.vector_space,&app.ui
	amber := fold ? pack_rgba8(255,70,60,255) : pack_rgba8(255,190,80,255)
	for i in 0 ..< warp_count(&e.mesh) {
		pixel := vector_mm_to_screen(vs,vr,warp_control(e,i))
		for step in ([2]int{1,int(e.mesh.cols)}) {
			if i+step >= warp_count(&e.mesh) || step == 1 && (i+1)%int(e.mesh.cols) == 0 { continue }
			draw_curve_ui(app,vr,warp_edge(e,i,step),true,false,{},fold ? amber : pack_rgba8(240,180,80,155))
		}
		draw_marker(ui,vr,pixel,e.selected[i] ? pack_rgba8(80,230,250,255) : amber)
	}
	if rect_contains(vr,ui.input.mouse_pos) && !ui.mouse_over_ui {
		for i in 0 ..< warp_count(&e.mesh) {
			p := vector_mm_to_screen(vs,vr,warp_control(e,i))
			d := p-ui.input.mouse_pos
			if d.x*d.x+d.y*d.y > 81 { continue }
			ui_push_quad(&ui.draw_list,{rect={p.x-6,p.y-6,p.x+6,p.y+6},clip_rect={vr.x0,vr.y0,vr.x1,vr.y1},border_color=amber,flags_border=16<<16})
			break
		}
	}
}
