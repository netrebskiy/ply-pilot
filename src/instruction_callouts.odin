package main

import "core:math"
import "core:mem"
import "core:slice"

// The saved link is an occurrence key and a step ID. Numbering and projected
// leader endpoints are resolved against the current document at display time.
Instr_Callout :: struct {
	key: u64,
	parent: u32,
	parent_center: Vec2_f64,
	anchor: Vec3_f64,
	extra: u32,
	// Zero-filled in older projects. Offset is in paper mm, after projection.
	offset: Vec2_f64,
	dot_version: u32,
}
#assert(size_of(Instr_Callout) <= 96)

instr_callout :: proc(o: Instr_Object) -> (x: Instr_Callout) {
	payload := o.text
	mem.copy(&x,&payload[0],size_of(x))
	return
}

instr_part_label :: proc(app: ^App_State,key: u64) -> string {
	i,ok := app.instr.usage.placement[key]
	if !ok || i < 0 {
		body,found := app.instr.body_index[key]
		if !found || app.instr.next_instance[body] == u32(body) { return "?" }
		ci := app_get_snapshot(app).model.bodies[body].component_idx
		i,ok = app.instr.usage.linked_placement[ci]
	}
	if !ok || i < 0 { return "?" }
	id := flat_item_computed_id(&app.vector_space.items[i])
	if id == "" || id[0] == '?' { return "?" }
	return id
}

// The first target stays inline for compatibility. Additional key/anchor
// pairs share one immutable pool record across edits and duplicated views.
Instr_Dot_V0 :: struct { key: u64, anchor: Vec3_f64 }
Instr_Dot :: struct { key: u64, anchor: Vec3_f64, offset: Vec2_f64 }

instr_dot_size :: proc(x: Instr_Callout) -> int {
	return x.dot_version == 0 ? size_of(Instr_Dot_V0) : size_of(Instr_Dot)
}

instr_dot_count :: proc(sp: ^String_Pool,x: Instr_Callout) -> int {
	return 1+len(str_pool_get(sp,x.extra))/instr_dot_size(x)
}

instr_callout_dots :: proc(sp: ^String_Pool,x: Instr_Callout) -> Bin_Reader {
	return {data=transmute([]u8)str_pool_get(sp,x.extra)}
}

instr_next_dot :: proc(r: ^Bin_Reader,x: ^Instr_Callout) -> bool {
	if r.pos >= len(r.data) { return false }
	if x.dot_version == 0 {
		d,ok := bin_read_val(r,Instr_Dot_V0)
		if ok { x.key,x.anchor,x.offset = d.key,d.anchor,{} }
		return ok
	}
	d,ok := bin_read_val(r,Instr_Dot)
	if ok { x.key,x.anchor,x.offset = d.key,d.anchor,d.offset }
	return ok
}

instr_callout_valid :: proc(sp: ^String_Pool,x: Instr_Callout) -> bool {
	if x.dot_version > 1 || !instr_offset_valid(x.offset) { return false }
	if x.extra == 0 { return true }
	it := instr_callout_dots(sp,x)
	if len(it.data) == 0 || len(it.data)%instr_dot_size(x) != 0 { return false }
	member := x
	for instr_next_dot(&it,&member) {
		if !fit_point_valid(member.anchor) || !instr_offset_valid(member.offset) { return false }
	}
	return true
}

instr_set_callout :: proc(o: ^Instr_Object,link: Instr_Callout) {
	x := link
	mem.copy(&o.text[0],&x,size_of(x))
}

instr_pack_callout :: proc(app: ^App_State,o: ^Instr_Object,first: Instr_Callout,extra: []Instr_Dot) {
	x := first
	x.dot_version = 1
	x.extra = str_pool_intern(&app.vector_space.str_pool,string(mem.slice_to_bytes(extra)))
	instr_set_callout(o,x)
}

// Never silently display a stale common ID if Arrange later splits a group.
instr_callout_text :: proc(app: ^App_State,link: Instr_Callout) -> string {
	id := instr_part_label(app,link.key)
	x := link
	it := instr_callout_dots(&app.vector_space.str_pool,x)
	for instr_next_dot(&it,&x) {
		if instr_part_label(app,x.key) != id { return "?" }
	}
	return id
}

instr_combine_callouts :: proc(app: ^App_State) -> bool {
	s := &app.instr
	marks := instr_marks(s)
	if len(marks) < 2 || len(marks) != len(s.selected) { return false }
	instr_resolve_maps(app)
	first := &s.objects[marks[0]]
	if first.kind != .Callout { return false }
	link := instr_callout(first^)
	id := instr_part_label(app,link.key)
	extra := make([dynamic]Instr_Dot,context.temp_allocator)
	for i in marks {
		o := s.objects[i]
		if o.kind != .Callout { return false }
		x := instr_callout(o)
		if x.parent != link.parent || id == "?" || instr_callout_text(app,x) != id {
			app_set_status(app,"Select callouts with the same part ID in one step")
			return false
		}
		it := instr_callout_dots(&app.vector_space.str_pool,x)
		if i != marks[0] { append(&extra,Instr_Dot{x.key,x.anchor,x.offset}) }
		for instr_next_dot(&it,&x) { append(&extra,Instr_Dot{x.key,x.anchor,x.offset}) }
	}
	instr_pack_callout(app,first,link,extra[:])
	keep := instr_object_id(first^)
	n := 0
	for o in s.objects {
		if key := instr_object_id(o); key != keep && s.selected[key] { continue }
		s.objects[n] = o
		n += 1
	}
	resize(&s.objects,n)
	clear(&s.selected)
	s.selected[keep] = true
	s.changed = true
	app_set_status(app,"%s · one callout for %d parts",id,1+len(extra))
	return true
}

when #config(CALLOUT_PROFILE,false) { profile_surfaces,profile_triangles,profile_mask_triangles: int }

// Seed the label search on the part. Keep this surface point as a fallback
// for models without usable edge topology in the step.
instr_callout_surface :: proc(app: ^App_State,v: Instr_View,i: int) -> (offset: Vec3_f64,dot: Vec2_f64,ok: bool) {
	snap := app_get_snapshot(app)
	when #config(CALLOUT_PROFILE,false) { profile_surfaces += 1 }
	m := &snap.model
	b := m.bodies[i]
	o,_ := instr_override(&app.instr,v.id,app.instr.keys[i])
	if o.visibility == BODY_FLAG_HIDDEN || !snap.body_fit[i].valid { return }
	box := snap.body_fit[i].fit
	center := (box.min+box.max)*0.5
	cam := instr_viewport_camera(v,{})
	_,_,forward := camera_basis(cam)
	size := instr_size(v)
	vp,_,_,_ := camera_view_proj(cam,size.x/size.y)
	best := 0.0
	for face in m.faces[b.face_start:][:b.face_count] {
		idx := m.mesh_indices[face.mesh_index_start:][:face.mesh_index_count]
		when #config(CALLOUT_PROFILE,false) { profile_triangles += len(idx)/3 }
		for j := 0; j+2 < len(idx); j += 3 {
			a := Vec3_f64(m.mesh_verts[idx[j]].pos)
			u := Vec3_f64(m.mesh_verts[idx[j+1]].pos)-a
			w := Vec3_f64(m.mesh_verts[idx[j+2]].pos)-a
			n := cross64(instr_stretch(o,u),instr_stretch(o,w))
			area := math.abs(dot64(instr_rotate(o,n),Vec3_f64(forward)))
			if area > best {
				candidate := a+(u+w)/3-center
				point := center+o.move+instr_rotate(o,instr_stretch(o,candidate))
				p := camera_project_point(vp,{0,0,size.x,size.y},Vec3(point))
				if p.x >= 0 && p.y >= 0 && p.x <= size.x && p.y <= size.y {
					best,offset,dot = area,candidate,v.pos+Vec2_f64(p)
				}
			}
		}
	}
	return offset,dot,best > 0
}

CALLOUT_INK :: 0xff111111
CALLOUT_RADIUS :: 0.5
CALLOUT_INSET :: 1.0
CALLOUT_OUTLINE :: 0.18

// Leave clear space around the glyphs even when the label has been rotated.
instr_callout_leader :: proc(o: Instr_Object,target: Vec2_f64) -> Instr_Stroke {
	center := instr_object_center(o)
	d := target-center
	cs,sn := math.cos(o.angle),math.sin(o.angle)
	local := Vec2_f64{d.x*cs+d.y*sn,d.y*cs-d.x*sn}
	half := instr_object_half(o)
	k := max(math.abs(local.x)/(half.x*0.78),math.abs(local.y)/half.y)
	return {target,k > 1 ? center+d/k : target,0.28,CALLOUT_INK,o.page}
}

// Compare in paper space so the wide step's aspect ratio and the occurrence's
// stretch both affect which edge is closest. Ignore triangulation seams.
Callout_Projection :: struct {
	model: u64,
	pivot,xrow,yrow: Vec3,
	center,size: Vec2,
	label: Vec2_f64,
}

Callout_Edge :: struct {
	using projection: Callout_Projection,
	dot,normal: Vec2_f64,
	best: f64,
}

callout_project :: proc(p: ^Callout_Edge,v: Vec3) -> Vec2 {
	d := v-p.pivot
	return p.center+Vec2{dot32(d,p.xrow),dot32(d,p.yrow)}
}

callout_segment :: proc(p: ^Callout_Edge,a,b: Vec2) {
	d := b-a
	lo,hi := instr_guide_interval({0,0,p.size.x,p.size.y},a,d,0)
	if lo >= hi { return }
	u := Vec2_f64(d)
	t := clamp(draw_dot(p.label-Vec2_f64(a),u)/max(1e-20,draw_dot(u,u)),f64(lo),f64(hi))
	q := Vec2_f64(a)+u*t
	for k in 0..<2 { q[k] = clamp(q[k],0,f64(p.size[k])) }
	dist := draw_dot(q-p.label,q-p.label)
	if dist < p.best { p.best,p.dot,p.normal = dist,q,draw_perp(u) }
}

// Intersect a short section of the leader with the projected solid. Use
// only the connected span touching the edge, including at holes and thin
// walls. The triangles may be split across faces and arrive in any order.
callout_inset :: proc(snap: ^Render_Snapshot,i: int,p: ^Callout_Edge) {
	d := p.dot-p.label
	if p.best<1e-12 { d = p.normal }
	if draw_dot(d,d)<1e-16 { return }
	d /= draw_len(d)
	reach :: 2*CALLOUT_INSET
	eps :: 1e-5 // Projected edges and mesh vertices use f32.
	low,high := -f64(reach),f64(reach)
	for k in 0..<2 {
		if abs(d[k])<1e-12 { continue }
		a,b := -p.dot[k]/d[k],(f64(p.size[k])-p.dot[k])/d[k]
		low,high = max(low,min(a,b)),min(high,max(a,b))
	}
	m := &snap.model
	body := m.bodies[i]
	spans := make([dynamic]Vec2_f64,0,0,context.temp_allocator)
	defer delete(spans)
	for face in m.faces[body.face_start:][:body.face_count] {
		idx := m.mesh_indices[face.mesh_index_start:][:face.mesh_index_count]
		for j := 0; j+2<len(idx); j+=3 {
			tri: [3]Vec2_f64
			for &v,k in tri {
				q := Vec2_f64(callout_project(p,m.mesh_verts[idx[j+k]].pos))-p.dot
				v = {draw_dot(d,q),draw_cross(d,q)}
			}
			if min(tri[0].y,tri[1].y,tri[2].y)>0 || max(tri[0].y,tri[1].y,tri[2].y)<=0 { continue }
			lo,hi := f64(reach),-f64(reach)
			for a,k in tri {
				b := tri[(k+1)%3]
				if (a.y>0)==(b.y>0) { continue }
				t := a.x+(b.x-a.x)*(a.y/(a.y-b.y))
				lo,hi = min(lo,t),max(hi,t)
			}
			lo,hi = max(low,lo),min(high,hi)
			if lo<=eps && hi>=reach {
				p.dot += d*CALLOUT_INSET
				return
			}
			if hi>lo { append(&spans,Vec2_f64{lo,hi}) }
		}
	}
	slice.sort_by(spans[:],proc(a,b: Vec2_f64) -> bool { return a.x<b.x })
	lo,hi := 0.0,-max(f64)
	for span in spans {
		if span.x>hi+eps {
			if span.x>eps { break }
			lo = span.x
		}
		hi = max(hi,span.y)
	}
	// Prefer continuing away from the label. Reverse if it is over the
	// part. Half of the clipped span keeps the dot centered on thin stock.
	if hi>=-eps { p.dot += d*(hi>eps ? hi : lo)*0.5 }
}

callout_nearest_edge :: proc(snap: ^Render_Snapshot,i: int,p: ^Callout_Edge) {
	m := &snap.model
	body := m.bodies[i]
	// The snapshot stores segment pairs in edge ID order before the markings.
	// Reuse the renderer's curve samples, including arcs and splines.
	verts := snap.edge_verts[:len(snap.edge_verts)-int(snap.marking_count)]
	for face in m.faces[body.face_start:][:body.face_count] {
		for loop in m.loops[face.loop_start:][:face.loop_count] {
			for co in m.coedges[loop.coedge_start:][:loop.coedge_count] {
				e := &m.edges[co.edge_id]
				if Curve_Type(e.curve_type) == .Line {
					callout_segment(p,callout_project(p,Vec3(e.p0)),callout_project(p,Vec3(e.p1)))
					continue
				}
				start,_ := slice.binary_search_by(verts,co.edge_id,proc(v: Edge_Vertex,id: u32) -> slice.Ordering {
					return slice.cmp(v.edge_id,id)
				})
				for j := start; j<len(verts) && verts[j].edge_id==co.edge_id; j+=2 {
					callout_segment(p,callout_project(p,verts[j].pos),callout_project(p,verts[j+1].pos))
				}
			}
		}
	}
}

instr_callout_anchor :: proc(app: ^App_State,v: Instr_View,x: Instr_Callout,label: Vec2_f64,preview: bool) -> (Vec2_f64,bool) {
	key := x.key
	s := &app.instr
	snap := app_get_snapshot(app)
	i,ok := s.body_index[key]
	if !ok || snap == nil || i >= len(snap.body_fit) || !snap.body_fit[i].valid { return {},false }
	o := instr_display_pose(s,v.id,key,preview)
	if o.visibility == BODY_FLAG_HIDDEN { return {},false }
	b := snap.body_fit[i].fit
	size := instr_size(v)
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(v,{}),size.x/size.y)
	pivot,center,xrow,yrow := step_projection(vp,b,o,1)
	// A canvas drag should only revisit the edges of the moving label's parts.
	// Store one result per occurrence in the step, independent of pan and zoom.
	slot := [2]u32{v.id,u32(i)}
	projection := Callout_Projection{snap.generation,pivot,xrow*size.x,yrow*size.y,center*size,size,label-v.pos}
	p: Callout_Edge
	if preview { p = s.callout_edges[slot] }
	if !preview || p.projection != projection {
		p = {projection=projection,best=max(f64)}
		callout_nearest_edge(snap,i,&p)
		if p.best!=max(f64) { callout_inset(snap,i,&p) }
		if preview { s.callout_edges[slot] = p }
	}
	if p.best == max(f64) {
		q := p.center+Vec2{dot32(Vec3(x.anchor),p.xrow),dot32(Vec3(x.anchor),p.yrow)}
		if q.x < 0 || q.y < 0 || q.x > size.x || q.y > size.y { return {},false }
		p.dot = Vec2_f64(q)
	}
	dot := p.dot+x.offset
	return v.pos+dot,dot.x >= 0 && dot.y >= 0 && dot.x <= f64(size.x) && dot.y <= f64(size.y)
}

instr_begin_callout_selection :: proc(app: ^App_State) {
	s := &app.instr
	if app.draw.tool == .Nodes || app.draw.parts_only { _ = instr_art_command(app,{action=.Tool,tool=.Off}) }
	clear(&s.selected)
	s.rope_edit,s.preview_view = 0,0
}

callout_layout :: proc(a: mem.Allocator) -> Callout_Layout {
	return Callout_Layout{
		heads=make(map[[2]int]int,a),obstacles=make([dynamic]Callout_Obstacle,a),
		blocked=make(map[[2]int]u64,a),nearby=make([dynamic]int,a),targets=make([dynamic]Callout_Target,a),
	}
}

instr_add_callouts :: proc(app: ^App_State,automatic: bool) -> bool {
	s := &app.instr
	if len(s.views) == 0 || !automatic && (instr_draft(s) || app_selected_part_count(app) == 0) { return false }
	instr_resolve_maps(app)
	// Manual and disabled maps still need the first visible step for each occurrence.
	if automatic { instr_resolve_usage(app) }
	// Group work by saved step. Reuse one background mask and obstacle grid.
	a := context.temp_allocator
	// Only the requested step for each occurrence can satisfy this run.
	Existing :: struct { index: int, anchor: Vec3_f64, offset: Vec2_f64 }
	placed := make(map[u64]Existing,a)
	skipped,added,existing := 0,0,0
	heads := make([]int,len(s.views),a)
	next := make([]int,len(s.keys),a)
	labels := make([]int,len(s.views),a)
	links := make([]int,len(s.objects),a)
	paper := make([]int,int(s.pages)+1,a)
	art := make([]int,len(paper),a)
	frames := make(map[u32][dynamic]int,a)
	for v,i in s.views {
		if !step_framed(app,v) { continue }
		if v.page not_in frames { frames[v.page] = make([dynamic]int,a) }
		append(&frames[v.page],i)
	}
	for o,i in s.objects {
		if o.kind == .Page { paper[o.page] = i+1; continue }
		if o.kind != .Callout {
			links[i],art[o.page] = art[o.page],i+1
			continue
		}
		x := instr_callout(o)
		index,ok := s.usage.order[x.parent]
		if !ok || !automatic && index != s.active { continue }
		it := instr_callout_dots(&app.vector_space.str_pool,x)
		matched := false
		for {
			if body,found := s.body_index[x.key]; found &&
			   (automatic ? s.usage.first[body] == x.parent : app.selected_parts[body]) {
				placed[x.key] = {i,x.anchor,x.offset}
				matched = true
			}
			if !instr_next_dot(&it,&x) { break }
		}
		if matched { existing += 1 }
		links[i],labels[index] = labels[index],i+1
	}
	for i := len(s.keys)-1; i>=0; i-=1 {
		index := s.active
		if automatic {
			id := s.usage.first[i]
			if id == 0 || s.keys[i] in placed { continue }
			index = s.usage.order[id]
		} else if !app.selected_parts[i] { continue }
		next[i],heads[index] = heads[index],i+1
	}
	layout := callout_layout(a)
	groups := make([dynamic][]Callout_Target,a)
	extra := make([dynamic]Instr_Dot,a)
	for head,index in heads {
		if head == 0 { continue }
		v := s.views[index]
		page: ^Instr_Object
		sheet: Instr_Object
		if k := paper[v.page]; k!=0 { sheet = s.objects[k-1]; page = &sheet }
		// Resolve all dots before placing text so an early label cannot
		// cover the target of a later occurrence in the same step.
		clear(&layout.blocked)
		clear(&layout.targets)
		for body := head; body != 0; body = next[body-1] {
			i := body-1
			key := s.keys[i]
			id := instr_part_label(app,key)
			if id == "?" { skipped += 1; continue }
			x := Instr_Callout{key=key,parent=v.id,parent_center=v.pos+instr_half(v)}
			if old,exists := placed[key]; exists {
				x.anchor,x.offset = old.anchor,old.offset
				if _,ok := instr_callout_anchor(app,v,x,instr_object_center(s.objects[old.index]),false); !ok { skipped += 1; continue }
				if added == 0 { instr_begin_callout_selection(app) }
				s.selected[instr_object_id(s.objects[old.index])] = true
				added += 1
				continue
			}
			anchor,target,ok := instr_callout_surface(app,v,i)
			if !ok { skipped += 1; continue }
			x.anchor = anchor
			append(&layout.targets,Callout_Target{link=x,dot=target,priority=draw_len(target-x.parent_center),id=id})
		}
		if len(layout.targets) == 0 { continue }
		if layout.mask == nil { layout.mask = new(Callout_Mask,a) }
		callout_background(app,index,layout.mask,page,art[v.page],links,frames[v.page][:])
		for job in layout.targets { callout_block_dot(&layout,job.dot) }
		clear(&layout.heads)
		clear(&layout.obstacles)
		layout.reach = 0
		for k := labels[index]; k!=0; k = links[k-1] {
			old := s.objects[k-1]
			x := instr_callout(old)
			it := instr_callout_dots(&app.vector_space.str_pool,x)
			for {
				dot,visible := instr_callout_anchor(app,v,x,instr_object_center(old),false)
				if !visible { dot = instr_object_center(old) }
				callout_reserve(&layout,old,dot)
				if !instr_next_dot(&it,&x) { break }
			}
		}
		// Only group newly created labels. Never absorb or move an author's
		// existing annotation. The single-step command still makes singles.
		slice.sort_by(layout.targets[:],proc(a,b: Callout_Target) -> bool {
			if a.id != b.id { return a.id < b.id }
			return a.priority == b.priority ? a.link.key < b.link.key : a.priority > b.priority
		})
		clear(&groups)
		for start := 0; start < len(layout.targets); {
			end := start+1
			if automatic {
				for end<len(layout.targets) && layout.targets[end].id==layout.targets[start].id { end += 1 }
			}
			append(&groups,layout.targets[start:end])
			start = end
		}
		slice.sort_by(groups[:],proc(a,b: []Callout_Target) -> bool {
			return a[0].priority > b[0].priority
		})
		for group in groups {
			pos,ok := instr_callout_position(&layout,v,group,page,instr_object_half(Instr_Object{kind=.Callout}))
			if !ok { skipped += len(group); continue }
			if !automatic && added == 0 { instr_begin_callout_selection(app) }
			s.next_object += 1
			o := Instr_Object{kind=.Callout,id=s.next_object,page=v.page}
			// Overlapping steps and ropes can put ink behind otherwise clear
			// text. Protect automatic labels without projecting other views.
			o.callout_paper = automatic || callout_coverage(layout.mask,pos,{5.5,2.8}) > 0
			o.pos = pos-instr_object_half(o)
			clear(&extra)
			for job,i in group {
				if i != 0 { append(&extra,Instr_Dot{job.link.key,job.link.anchor,job.link.offset}) }
				dot,_ := instr_callout_anchor(app,v,job.link,pos,false)
				callout_reserve(&layout,o,dot)
			}
			instr_pack_callout(app,&o,group[0].link,extra[:])
			append(&s.objects,o)
			if !automatic { s.selected[instr_object_id(o)] = true }
			s.changed = true
			added += 1
		}
	}
	if automatic {
		app_set_status(app,"Part ID callouts · %d added · %d existing · %d skipped",added,existing,skipped)
		return true
	}
	if skipped > 0 { app_set_status(app,"%d skipped · use visible parts with sheet IDs and leave room for labels",skipped) }
	return added > 0
}

// Scale the offset of the label center without changing its printed size.
instr_scale_callout :: proc(o: ^Instr_Object,x: Instr_Callout,ratio: f64) {
	if ratio != 1 { o.pos += (instr_object_center(o^)-x.parent_center)*(ratio-1) }
}

// Carry labels through page layout and step moves. Explicitly moved labels
// already have their final coordinates. A step always owns its label's page.
instr_follow_callouts :: proc(s: ^Instr_State,ratios: map[u32]f64 = nil) {
	order: map[u32]int
	for &o in s.objects {
		if o.kind != .Callout { continue }
		if order == nil {
			order = make(map[u32]int,context.temp_allocator)
			for v,i in s.views { order[v.id] = i }
		}
		x := instr_callout(o)
		i,ok := order[x.parent]
		if !ok { continue }
		v := s.views[i]
		center := v.pos+instr_half(v)
		if !s.selected[instr_object_id(o)] {
			if ratio,scaled := ratios[v.id]; scaled { instr_scale_callout(&o,x,ratio) }
			o.pos += center-x.parent_center
		}
		o.page = v.page
		x.parent_center = center
		mem.copy(&o.text[0],&x,size_of(x))
	}
}

instr_draw_callout :: proc(app: ^App_State,o: Instr_Object,offsets: []Vec2_f64,stationary: bool) {
	s,c := &app.instr,&app.instr.board
	instr_resolve_maps(app)
	x := instr_callout(o)
	i,ok := s.usage.order[x.parent]
	if !ok { return }
	base := s.views[i]
	v := property_step(s,base)
	selected := s.selected[instr_object_id(o)]
	if !stationary && s.selected[u64(v.id)] {
		if instr_preview_placement(&s.edit) { instr_place_view(s.edit.placement,&v) }
		v.pos += s.edit.offset
	}
	label := o
	if !selected || instr_scale_with_parent(s,o) {
		instr_scale_callout(&label,x,instr_half(v).x/instr_half(base).x)
		label.pos += v.pos+instr_half(v)-x.parent_center
	}
	v.pos += instr_shift(offsets,i)
	// A leader can cross the canvas even when both ends are off screen.
	bounds := instr_object_bounds(label)
	r := instr_position(c,bounds.min,Vec2(bounds.max-bounds.min))
	frame := instr_position(c,v.pos,instr_size(v))
	pad := 6+c.zoom*(CALLOUT_RADIUS+CALLOUT_OUTLINE)
	if !s.edit.leader_drag && !instr_box_hit(c.rect,{min(r.x0,frame.x0)-pad,min(r.y0,frame.y0)-pad,
	                                               max(r.x1,frame.x1)+pad,max(r.y1,frame.y1)+pad}) { return }
	center := instr_object_center(label)
	text := instr_callout_text(app,x)
	if label.arrow_hidden {
		if instr_object_visible(c,label) { instr_label(app,label,text) }
		return
	}
	it := instr_callout_dots(&app.vector_space.str_pool,x)
	dots: []Instr_Dot
	if s.proposal.valid { dots = s.proposal.objects[o.id].dots }
	for n := 1; ; n += 1 {
		active := selected && s.leader == n
		if n>1 && len(dots)>0 { x.offset = dots[n-2].offset }
		target,visible := instr_callout_anchor(app,v,x,center,true)
		if active { target += s.edit.leader_delta }
		if visible {
			l := instr_callout_leader(label,target)
			origin := Vec2{c.rect.x0,c.rect.y0}
			a := canvas_screen(origin,c.pan,c.zoom,l.a)
			b := canvas_screen(origin,c.pan,c.zoom,l.b)
			transparency := 1-app.k3.cb.dim_alpha
			color := ui_apply_alpha(l.color,transparency)
			white := ui_apply_alpha(0xffffffff,transparency)
			width := max(active ? 2 : 1,c.zoom*f32(l.width))
			diameter := max(active ? 10 : 2.6,2*c.zoom*CALLOUT_RADIUS)
			extra := 2*max(0.75,c.zoom*CALLOUT_OUTLINE)
			if selected && len(s.selected) == 1 && !app.draw.parts_only {
				accent := ui_theme_color(&app.ui,.Selection_Outline)
				if !active { overlay_line(app,c.rect,a,a,accent,max(9,diameter+extra+3)) }
				if active { color = accent }
			}
			overlay_line(app,c.rect,a,b,white,width+extra)
			overlay_line(app,c.rect,a,a,white,diameter+extra)
			overlay_line(app,c.rect,a,b,color,width)
			overlay_line(app,c.rect,a,a,color,diameter)
		} else { text = "?" }
		if !instr_next_dot(&it,&x) { break }
	}
	if !instr_box_hit(c.rect,{r.x0-4,r.y0-4,r.x1+4,r.y1+4}) { return }
	instr_label(app,label,text)
}
