package main

import "core:math"
import "core:slice"

// Controls are indexed as anchor, outgoing, incoming for each knot.
Rope_Mode :: enum u8 { Free, Auto, Aligned, Vector }
Rope_Knot :: struct {
	p: [3]Vec3_f64,
	mode: [2]Rope_Mode,
}

// Only rope records use key and face as a range. Closed paths own no duplicate endpoint.
ROPE_CLOSED :: u32(1<<31)
ROPE_HIDDEN :: u32(1<<30)
ROPE_FADE :: u32(1<<29)
ROPE_XRAY :: u32(1<<28)
ROPE_FLAGS :: ROPE_CLOSED | ROPE_HIDDEN | ROPE_FADE | ROPE_XRAY
rope_closed :: proc(d: Instr_Detail) -> bool { return d.face & ROPE_CLOSED != 0 }
rope_path :: proc(s: ^Instr_State,d: Instr_Detail) -> []Rope_Knot {
	return s.knots[int(d.key):][:int(d.face & ~ROPE_FLAGS)]
}

rope_import :: proc(s: ^Instr_State,d: ^Instr_Detail) {
	d.key,d.face = u64(len(s.knots)),2
	append(&s.knots,Rope_Knot{p={d.p[0],d.p[1],d.p[0]}},Rope_Knot{p={d.p[3],d.p[3],d.p[2]}})
	d.p = {}
}

rope_valid :: proc(path: []Rope_Knot) -> bool {
	for k in path {
		for p in k.p { for value in p { if !(math.abs(value)<1e12) { return false } } }
		for m in k.mode { if m > .Vector { return false } }
	}
	return true
}

// Knot-based ropes leave the legacy cubic unused. Store percentages removed
// from each end so zero-filled records retain the entire curve.
rope_property :: proc(d: Instr_Detail,field: Inspector_Field) -> f64 {
	if field == .Rope_Start { return d.p[0].x }
	if field == .Rope_End { return 100-d.p[0].y }
	return 2*d.radius
}

rope_trim :: proc(d: ^Instr_Detail,start: bool,value: f64) -> bool {
	if !(value >= 0 && value <= 100) { return false }
	if start {
		if value > 100-d.p[0].y { return false }
		d.p[0].x = value
	} else {
		if value < d.p[0].x { return false }
		d.p[0].y = 100-value
	}
	return true
}

rope_range :: proc(path: []Rope_Knot,d: Instr_Detail) -> (first,limit: int) {
	n := f64(rope_spans(path,rope_closed(d)))
	first = int(n*d.p[0].x/100)
	limit = int(math.ceil(n*(100-d.p[0].y)/100))
	if d.p[0].x == 100-d.p[0].y { limit = first }
	return
}

// Restrict the cubic exactly using the positions and derivatives at both cuts.
rope_geometry :: proc(path: []Rope_Knot,i: int,d: Instr_Detail) -> [4]Vec3_f64 {
	p := rope_cubic(path,i)
	n := f64(rope_spans(path,rope_closed(d)))
	a,b := max(0,n*d.p[0].x/100-f64(i)),min(1,n*(100-d.p[0].y)/100-f64(i))
	if a == 0 && b == 1 { return p }
	eval :: proc(p: [4]Vec3_f64,t: f64) -> (Vec3_f64,Vec3_f64) {
		s := 1-t
		u,v,w := s*p[0]+t*p[1],s*p[1]+t*p[2],s*p[2]+t*p[3]
		l,r := s*u+t*v,s*v+t*w
		return s*l+t*r,r-l
	}
	x,u := eval(p,a)
	y,v := eval(p,b)
	return {x,x+(b-a)*u,y-(b-a)*v,y}
}

rope_verify :: proc(s: ^Instr_State) -> bool {
	ranges := make(map[u64]int,context.temp_allocator)
	start := 0
	for d in s.details {
		if d.kind != .Rope { continue }
		if !(d.p[0].x >= 0 && d.p[0].y >= 0 && d.p[0].x <= 100-d.p[0].y) { return false }
		n := int(d.face & ~ROPE_FLAGS)
		if n < (rope_closed(d) ? 3 : 2) || d.key > u64(len(s.knots)) || n > len(s.knots)-int(d.key) { return false }
		if prior,ok := ranges[d.key]; ok { if prior != n { return false }; continue }
		ranges[d.key] = n
		start += n
	}
	for i := 0; i < start; {
		n := ranges[u64(i)]
		if n == 0 { return false }
		i += n
	}
	return start == len(s.knots) && rope_valid(s.knots[:])
}

// Replace a single owned range. A control move has no tail to shift.
rope_store :: proc(s: ^Instr_State,index: int,path: []Rope_Knot) {
	d := &s.details[index]
	for other,i in s.details {
		if i != index && other.kind == .Rope && other.key == d.key {
			d.key = u64(len(s.knots))
			d.face = (d.face & ROPE_FLAGS) | u32(len(path))
			append(&s.knots,..path)
			return
		}
	}
	first,old := int(d.key),len(rope_path(s,d^))
	delta := len(path)-old
	if delta != 0 {
		n := len(s.knots)
		if delta > 0 { resize(&s.knots,n+delta) }
		copy(s.knots[first+len(path):],s.knots[first+old:n])
		if delta < 0 { resize(&s.knots,n+delta) }
		for &other in s.details {
			if other.kind == .Rope && other.key > d.key { other.key = u64(int(other.key)+delta) }
		}
		d.face = (d.face & ROPE_FLAGS) | u32(len(path))
	}
	copy(s.knots[first:],path)
}

// An anchor changes its own knot and the automatic handles on its neighbors.
// Capture this set once, before mouse motion. An empty list means the full path.
rope_touch :: proc(e: ^Instr_Edit,s: ^Instr_State) {
	if !s.rope_nodes || e.dissolving { return }
	n := len(e.path)
	closed := rope_closed(s.details[s.rope_edit-1])
	clear(&e.touched)
	if e.sag {
		append(&e.touched,e.span,(e.span+1)%n)
	} else if e.extruding {
		append(&e.touched,e.first ? 0 : n-2,e.first ? 1 : n-1)
	} else {
		for id in s.controls {
			i := id/3
			append(&e.touched,i)
			if id%3 != 0 { continue }
			if i > 0 || closed { append(&e.touched,(i+n-1)%n) }
			if i+1 < n || closed { append(&e.touched,(i+1)%n) }
		}
	}
	slice.sort(e.touched[:])
	count := 0
	for i in e.touched {
		if count == 0 || e.touched[count-1] != i { e.touched[count] = i; count += 1 }
	}
	resize(&e.touched,count)
}

rope_spans :: proc(path: []Rope_Knot,closed: bool) -> int { return len(path)-(closed ? 0 : 1) }

rope_controls :: proc(n,i: int) -> [4]int {
	j := (i+1)%n
	return {3*i,3*i+1,3*j+2,3*j}
}

rope_cubic :: proc(path: []Rope_Knot,i: int) -> (p: [4]Vec3_f64) {
	for id,k in rope_controls(len(path),i) { p[k] = path[id/3].p[id%3] }
	return
}

rope_auto :: proc(p: Vec3_f64) -> Rope_Knot { return {p={p,p,p},mode={.Auto,.Auto}} }

rope_smooth :: proc(path: []Rope_Knot,closed: bool) {
	for i in 0 ..< len(path) { rope_smooth_knot(path,closed,i) }
}

rope_smooth_knot :: proc(path: []Rope_Knot,closed: bool,i: int) {
	n,k := len(path),&path[i]
	a,b := path[(i+n-1)%n].p[0],path[(i+1)%n].p[0]
	if !closed && i == 0 { a = k.p[0] }
	if !closed && i == n-1 { b = k.p[0] }
	u,v := b-k.p[0],a-k.p[0]
	t := u/max(1e-12,length64(u))-v/max(1e-12,length64(v))
	t /= max(1e-12,length64(t))
	for m,j in k.mode {
		dir := j == 0 ? u : v
		if m == .Auto { k.p[j+1] = k.p[0]+t*(length64(dir)*(j == 0 ? 1.0 : -1.0)/3) }
		if m == .Vector { k.p[j+1] = k.p[0]+dir/3 }
	}
}

rope_pull :: proc(k: ^Rope_Knot,j: int) {
	other := 3-j
	if k.mode[j-1] == .Auto {
		k.mode[j-1] = .Aligned
		if k.mode[other-1] == .Auto { k.mode[other-1] = .Aligned }
	}
	if k.mode[j-1] == .Vector { k.mode[j-1] = .Free }
	if k.mode[j-1] != .Aligned || k.mode[other-1] == .Vector { return }
	d := k.p[j]-k.p[0]
	k.mode[other-1] = .Aligned
	if length64(d) > 1e-10 { k.p[other] = k.p[0]-d*(length64(k.p[other]-k.p[0])/length64(d)) }
}

rope_split :: proc(path: []Rope_Knot,i: int,t: f64) -> []Rope_Knot {
	out := make([]Rope_Knot,len(path)+1,context.temp_allocator)
	copy(out,path[:i+1])
	copy(out[i+2:],path[i+1:])
	a,b := &out[i],&out[(i+2)%len(out)]
	// de Casteljau gives the exact two cubics, including the closing segment.
	p := rope_cubic(path,i)
	u := 1-t
	l,m,r := u*p[0]+t*p[1],u*p[1]+t*p[2],u*p[2]+t*p[3]
	h,g := u*l+t*m,u*m+t*r
	a.p[1],b.p[2] = l,r
	a.mode,b.mode = {},{}
	out[i+1] = {p={u*h+t*g,g,h},mode={.Aligned,.Aligned}}
	return out
}

rope_only :: proc(s: ^Instr_State,id: int) {
	clear(&s.controls)
	clear(&s.segments)
	s.rope_press = {}
	if id >= 0 { s.controls[id] = true }
}

rope_anchor :: proc(s: ^Instr_State) -> int {
	if len(s.controls) != 1 { return -1 }
	for id in s.controls { if id%3 == 0 { return id/3 } }
	return -1
}

rope_extend :: proc(path: []Rope_Knot,first: bool,p: Vec3_f64,a: ^[dynamic]Rope_Knot) {
	if first { append(a,rope_auto(p)) }
	append(a,..path)
	if !first { append(a,rope_auto(p)) }
	i,j := first ? 1 : len(path)-1,first ? 1 : 0
	a^[i].mode[j] = .Auto
	rope_smooth(a^[:],false)
}

// Least squares fit to the two original spans with fixed outer anchors.
rope_dissolve :: proc(path: []Rope_Knot,i: int) {
	l,r := (i+len(path)-1)%len(path),(i+1)%len(path)
	u,v := rope_cubic(path,l),rope_cubic(path,i)
	x,y: Vec3_f64
	aa,ab,bb: f64
	for sample in 1 ..< 16 {
		t := f64(sample)/16
		p,q := t < 0.5 ? u : v,t < 0.5 ? t*2 : t*2-1
		g,h := 1-q,1-t
		at := p[0]*g*g*g+3*q*g*g*p[1]+3*q*q*g*p[2]+q*q*q*p[3]-u[0]*h*h*h-v[3]*t*t*t
		a,b := 3*t*h*h,3*t*t*h
		aa += a*a
		ab += a*b
		bb += b*b
		x += a*at
		y += b*at
	}
	det := aa*bb-ab*ab
	path[l].p[1],path[r].p[2] = (x*bb-y*ab)/det,(y*aa-x*ab)/det
	path[l].mode[0],path[r].mode[1] = .Free,.Free
}

rope_action :: proc(app: ^App_State,c: Cmd_Instr) -> bool {
	s := &app.instr
	if !instr_has_rope(s) || !s.rope_nodes { return false }
	d := &s.details[s.rope_edit-1]
	path := rope_path(s,d^)
	closed,n := rope_closed(d^),len(path)
	anchor := rope_anchor(s)
	#partial switch c.action {
	case .Knot:
		if int(c.id) >= 3*n { return false }
		if !c.add { rope_only(s,-1) }
		s.controls[int(c.id)] = true
		return true
	case .Extrude:
		if closed || anchor != 0 && anchor != n-1 { return false }
		first := anchor == 0
		if c.keep {
			if !instr_edit_begin(app,{mode=.Move,delta=c.delta}) { return false }
			e := &s.edit
			e.extruding,e.first = true,first
			rope_extend(path,first,path[anchor].p[0],&e.source)
			resize(&e.path,n+1)
			copy(e.path[:],e.source[:])
			rope_touch(e,s)
			return true
		}
		if length64(c.direction-path[anchor].p[0]) < 1e-7 { return false }
		out := make([dynamic]Rope_Knot,context.temp_allocator)
		rope_extend(path,first,c.direction,&out)
		if !rope_valid(out[:]) { return false }
		rope_store(s,s.rope_edit-1,out[:])
		rope_only(s,first ? 0 : 3*n)
	case .Insert_Knot:
		if int(c.id) >= rope_spans(path,closed) || !(c.delta.x > 0.001 && c.delta.x < 0.999) { return false }
		rope_store(s,s.rope_edit-1,rope_split(path,int(c.id),f64(c.delta.x)))
		rope_only(s,3*(int(c.id)+1))
	case .Delete_Knots,.Dissolve:
		if c.action == .Dissolve {
			if anchor < 0 || !closed && (anchor == 0 || anchor == n-1) || closed && n <= 3 { return false }
			if c.keep {
				if !instr_edit_begin(app,{mode=.Move}) { return false }
				e := &s.edit
				rope_dissolve(e.path[:],anchor)
				ordered_remove(&e.path,anchor)
				rope_smooth(e.path[:],closed)
				clear(&e.touched)
				e.dissolving,e.modified = true,true
				app_set_status(app,"Dissolve knot · Enter or click to confirm · Esc to cancel")
				return true
			}
			path = slice.clone(path,context.temp_allocator)
			rope_dissolve(path,anchor)
		}
		out := make([dynamic]Rope_Knot,context.temp_allocator)
		for k,i in path { if !s.controls[3*i] { append(&out,k) } }
		if len(out) == n || len(out) < (closed ? 3 : 2) { return false }
		rope_smooth(out[:],closed)
		rope_store(s,s.rope_edit-1,out[:])
		rope_only(s,-1)
	case .Toggle_Closed:
		if n < 3 || c.keep && (closed || !s.controls[0] || !s.controls[3*n-3]) { return false }
		path = rope_private(s,s.rope_edit-1)
		if !closed {
			path[0].mode[1],path[n-1].mode[0] = .Auto,.Auto
		}
		d.face ~= ROPE_CLOSED
		rope_smooth(path,!closed)
	case .Handle_Type:
		if c.id > 3 || len(s.controls) == 0 { return false }
		path = rope_private(s,s.rope_edit-1)
		for &k,i in path {
			for j in 1 ..= 2 {
				if !s.controls[3*i] && !s.controls[3*i+j] { continue }
				k.mode[j-1] = Rope_Mode(c.id)
				if k.mode[j-1] == .Aligned { rope_pull(&k,j) }
			}
		}
		rope_smooth(path,closed)
	case: return false
	}
	s.changed = true
	return true
}

rope_preview :: proc(s: ^Instr_State,d: Instr_Detail,index: int,preview: bool) -> []Rope_Knot {
	if preview && s.edit.rope && len(s.edit.copies) == 0 && s.rope_edit == index+1 { return s.edit.path[:] }
	return rope_path(s,d)
}

Rope_Snap :: struct { found: bool, center: Vec3_f64, edge_id: u32 }

// Only inspect loops of the visible face. Compare projected rim distances but
// keep the exact model-space center, including the step's occurrence transform.
rope_rim :: proc(s: ^Instr_State,snap: ^Render_Snapshot,view: Instr_View,fid: u32,area: Rect,mouse: Vec2) -> (result: Rope_Snap) {
	m := &snap.model
	if int(fid) >= len(m.faces) { return }
	f := m.faces[fid]
	if int(f.body_id) >= len(s.keys) || !instr_visible(s,snap,int(f.body_id)) { return }
	o,_ := instr_override(s,view.id,s.keys[f.body_id])
	box := snap.body_fit[f.body_id].fit
	center := (box.min+box.max)*0.5
	cam := instr_viewport_camera(view,area)
	vp,_,_,_ := camera_view_proj(cam,rect_width(area)/max(1,rect_height(area)))
	best := f64(10)
	// A cylindrical display wall may carry no loops. Its planar caps still
	// own both circular rims. Restrict that fallback to this occurrence.
	body := m.bodies[f.body_id]
	faces := m.faces[fid:][:1]
	if Surface_Type(f.surface_type) == .Cylinder { faces = m.faces[body.face_start:][:body.face_count] }
	for face in faces {
		for loop in m.loops[face.loop_start:][:face.loop_count] {
			for co in m.coedges[loop.coedge_start:][:loop.coedge_count] {
				edge := m.edges[co.edge_id]
				if Curve_Type(edge.curve_type) != .Circle { continue }
				prev: Vec2
				for i in 0..=32 {
					p := brep_eval_edge(m,edge,f64(i)/32)
					q := center+o.move+instr_rotate(o,instr_stretch(o,p-center))
					pt := camera_project_point(vp,area,Vec3(q))
					u,v := Vec2_f64(mouse-prev),Vec2_f64(pt-prev)
					prev = pt
					if i == 0 { continue }
					dist := draw_len(u-v*clamp(draw_dot(u,v)/max(1e-12,draw_dot(v,v)),0,1))
					if dist >= best { continue }
					best = dist
					result = {true,center+o.move+instr_rotate(o,instr_stretch(o,edge.p0-center)),co.edge_id}
				}
			}
		}
	}
	return
}

rope_pick :: proc(app: ^App_State,input: UI_Input) -> Rope_Snap {
	e := &app.instr.edit
	hover := !input.mouse_left_dn && !input.mouse_left_up && !e.confirm
	fid,mouse,waiting := instr_pick_surface(app,input.mouse_pos,.Rim,hover)
	if waiting { return e.rim }
	if fid == max(u32) { return {} }
	return rope_rim(&app.instr,app_get_snapshot(app),instr_work_view(app),fid,app.ui.design_rect,mouse)
}

rope_place :: proc(app: ^App_State,input: UI_Input) {
	e := &app.instr.edit
	area := app.ui.design_rect
	if !rect_contains(area,input.mouse_pos) || app.ui.mouse_over_ui {
		e.rim,e.pick_requested = {},false
		return
	}
	cam := instr_viewport_camera(instr_work_view(app),area)
	r,u,_ := camera_basis(cam)
	d := (input.mouse_pos-rect_center(area))*(2*camera_ortho_half_height(cam)/max(1,rect_height(area)))
	e.rim = rope_pick(app,input)
	e.cursor = e.rim.found ? e.rim.center : Vec3_f64(cam.target+r*d.x-u*d.y)
	if e.phase == 2 {
		e.path[1] = rope_auto(e.cursor)
		rope_smooth(e.path[:],false)
	}
	if !input.mouse_left_dn && !e.confirm { return }
	e.confirm = false
	if e.phase == 0 {
		e.path[0],e.phase = rope_auto(e.cursor),1
		app_set_status(app,"E to extend the rope · Esc to cancel")
	} else if e.phase == 2 && length64(e.path[0].p[0]-e.cursor)>1e-6 {
		e.valid,e.modified = true,true
		_ = app_execute_command(app,Cmd_Instr{action=.Accept_Edit})
	}
}

rope_private :: proc(s: ^Instr_State,index: int) -> []Rope_Knot {
	d := &s.details[index]
	for other,i in s.details {
		if i != index && other.kind == .Rope && other.key == d.key {
			first,n := int(d.key),len(rope_path(s,d^))
			d.key = u64(len(s.knots))
			resize(&s.knots,len(s.knots)+n)
			copy(s.knots[int(d.key):],s.knots[first:first+n])
			break
		}
	}
	return rope_path(s,d^)
}
