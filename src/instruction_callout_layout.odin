package main

import "core:math"
import "base:intrinsics"

// One scratch image for the current step. Project visible triangles into
// paper space; no renderer, texture readback or mesh copy is needed.
CALLOUT_RES :: 160
Callout_Mask :: struct {
	origin,scale: Vec2_f64,
	sum: [CALLOUT_RES+1][CALLOUT_RES+1]i32,
}

callout_pixel :: proc(p: Vec2_f64) -> [2]int {
	return {int(clamp(p.x,0,CALLOUT_RES)),int(clamp(p.y,0,CALLOUT_RES))}
}

callout_mark :: proc(m: ^Callout_Mask,lo,hi: Vec2_f64) {
	a := callout_pixel(lo)
	b := callout_pixel(hi+{1,1})
	for y in a.y..<b.y {
		for x in a.x..<b.x { m.sum[y+1][x+1] = 1 }
	}
}

// Mark the span of each triangle at the center of each paper row. Always
// retain thin or edge-on geometry by sampling at least one row.
callout_triangle :: proc(m: ^Callout_Mask,a0,b0,c0: Vec2) {
	a,b,c := a0,b0,c0
	if a.y > b.y { a,b = b,a }
	if b.y > c.y { b,c = c,b }
	if a.y > b.y { a,b = b,a }
	if c.y < 0 || a.y >= CALLOUT_RES { return }
	y0,y1 := int(max(0,a.y)),int(min(CALLOUT_RES-1,c.y))
	if y0 == y1 {
		lo := int(clamp(min(a.x,b.x,c.x),0,CALLOUT_RES))
		hi := int(clamp(max(a.x,b.x,c.x)+1,0,CALLOUT_RES))
		for x in lo..<hi { m.sum[y0+1][x+1] = 1 }
		return
	}
	ac := (c.x-a.x)/(c.y-a.y)
	ab := (b.x-a.x)/max(1e-8,b.y-a.y)
	bc := (c.x-b.x)/max(1e-8,c.y-b.y)
	for y in y0..=y1 {
		t := clamp(f32(y)+0.5,a.y,c.y)
		l := a.x+(t-a.y)*ac
		r := t < b.y ? a.x+(t-a.y)*ab : b.x+(t-b.y)*bc
		if l > r { l,r = r,l }
		for x in int(clamp(l,0,CALLOUT_RES))..<int(clamp(r+1,0,CALLOUT_RES)) { m.sum[y+1][x+1] = 1 }
	}
}

callout_background :: proc(app: ^App_State,index: int,m: ^Callout_Mask,page: ^Instr_Object,art: int,links: []int,frames: []int = nil) {
	s := &app.instr
	v := s.views[index]
	snap := app_get_snapshot(app)
	size := instr_size(v)
	m^ = {origin=v.pos,scale=Vec2_f64{CALLOUT_RES,CALLOUT_RES}/Vec2_f64(size)}
	vp,_,_,_ := camera_view_proj(instr_viewport_camera(v,{}),size.x/size.y)
	for key,i in s.keys {
		fit := &snap.body_fit[i]
		if !fit.valid { continue }
		o,_ := instr_override(s,v.id,key)
		if o.visibility == BODY_FLAG_HIDDEN { continue }
		// The saved camera is orthographic. Fold the pose and projection
		// into two rows once per occurrence, including nonuniform stretches.
		pivot,center,xrow,yrow := step_projection(vp,fit.fit,o,CALLOUT_RES)
		body := snap.model.bodies[i]
		for face in snap.model.faces[body.face_start:][:body.face_count] {
			indices := snap.model.mesh_indices[face.mesh_index_start:][:face.mesh_index_count]
			when #config(CALLOUT_PROFILE,false) { profile_mask_triangles += len(indices)/3 }
			for j := 0; j+2 < len(indices); j += 3 {
				points: [3]Vec2
				for &p,k in points {
					d := snap.model.mesh_verts[indices[j+k]].pos-pivot
					p = center+Vec2{dot32(d,xrow),dot32(d,yrow)}
				}
				callout_triangle(m,points[0],points[1],points[2])
			}
		}
	}
	if page != nil {
		for sh in s.usage.pages[v.page].sheets {
			f := instr_map_frame(s,sh)
			if f.hidden { continue }
			p := page.pos+f.pos-v.pos
			callout_mark(m,p*m.scale,(p+f.size)*m.scale)
		}
	}
	// Other framed steps and paper annotations can lie inside the step frame.
	// Only mark the painted ribbon of an arrow, not its entire bounding box.
	frame := BBox2_f64{v.pos,v.pos+Vec2_f64(size)}
	for i in frames {
		if i == index { continue }
		b := ink_bounds(&app.vector_space,step_paint(app,s.views[i]))
		if draw_overlaps(frame,b) { callout_mark(m,(b.min-v.pos)*m.scale,(b.max-v.pos)*m.scale) }
	}
	for k := art; k!=0; k = links[k-1] {
		o := s.objects[k-1]
		if o.kind == .Frame || o.kind == .Divider {
			_ = ink_intersection(&app.vector_space,o,frame,m)
			continue
		}
		b := ink_bounds(&app.vector_space,o)
		if !draw_overlaps(frame,b) { continue }
		if o.kind == .Arrow {
			sections := instr_arrow_sections(o,instr_arrow(o))
			for j in 1..<len(sections) {
				a,b := sections[j-1],sections[j]
				p,q := Vec2((a.a-v.pos)*m.scale),Vec2((a.b-v.pos)*m.scale)
				r,t := Vec2((b.a-v.pos)*m.scale),Vec2((b.b-v.pos)*m.scale)
				callout_triangle(m,p,q,r)
				callout_triangle(m,q,r,t)
			}
		} else {
			callout_mark(m,(b.min-v.pos)*m.scale,(b.max-v.pos)*m.scale)
		}
	}
	// Summed area table for constant-time label footprint queries.
	for y in 1..=CALLOUT_RES {
		row: i32
		for x in 1..=CALLOUT_RES {
			row += m.sum[y][x]
			m.sum[y][x] = row+m.sum[y-1][x]
		}
	}
}

callout_coverage :: proc(m: ^Callout_Mask,p,h: Vec2_f64) -> f64 {
	a := callout_pixel((p-h-m.origin)*m.scale)
	b := callout_pixel((p+h-m.origin)*m.scale+{1,1})
	n := m.sum[b.y][b.x]-m.sum[a.y][b.x]-m.sum[b.y][a.x]+m.sum[a.y][a.x]
	return f64(n)/f64(max(1,(b.x-a.x)*(b.y-a.y)))
}

// Each bit represents one possible center on a 2 mm grid. A dot, label or
// leader that rules out a position does so for every later part in this step.
CALLOUT_PITCH :: 2
CALLOUT_RANGE :: 48
Callout_Obstacle :: struct {
	box: BBox2_f64,
	a,b: Vec2_f64,
	next: int,
}
Callout_Target :: struct { link: Instr_Callout, dot: Vec2_f64, priority: f64, id: string, hidden: bool }

Callout_Layout :: struct {
	blocked: map[[2]int]u64,
	targets: [dynamic]Callout_Target,
	heads: map[[2]int]int,
	obstacles: [dynamic]Callout_Obstacle,
	nearby: [dynamic]int,
	reach: f64,
	mask: ^Callout_Mask,
}

callout_block_dot :: proc(layout: ^Callout_Layout,p: Vec2_f64) {
	q := (p-layout.mask.origin)/CALLOUT_PITCH
	for y in int(math.ceil(q.y-4.5/CALLOUT_PITCH))..=int(math.floor(q.y+4.5/CALLOUT_PITCH)) {
		for x in max(0,int(math.ceil(q.x-8.0/CALLOUT_PITCH)))..=int(math.floor(q.x+8.0/CALLOUT_PITCH)) {
			layout.blocked[{x/64,y}] |= u64(1)<<uint(x%64)
		}
	}
}

callout_cell :: proc(p: Vec2_f64) -> [2]int {
	return {int(math.floor(p.x/96)),int(math.floor(p.y/96))}
}

callout_reserve :: proc(layout: ^Callout_Layout,o: Instr_Object,target: Vec2_f64) {
	box := instr_object_bounds(o)
	center := (box.min+box.max)*0.5
	dot := o.arrow_hidden ? center : target
	leader := instr_callout_leader(o,dot)
	slot := callout_cell(center)
	append(&layout.obstacles,Callout_Obstacle{box,dot,leader.b,layout.heads[slot]})
	layout.heads[slot] = len(layout.obstacles)
	layout.reach = max(layout.reach,draw_len(box.max-center),draw_len(dot-center))
}

// Reject a site permanently only for collisions with the text. Whether the
// new leader is clear depends on the particular part being labelled.
callout_clear :: proc(layout: ^Callout_Layout,p,target: Vec2_f64,h: Vec2_f64) -> (clear,crossed,blocked: bool) {
	d := target-p
	end := p+d/max(math.abs(d.x)/(h.x*0.78),math.abs(d.y)/h.y)
	gap := Vec2_f64{1,1}
	box := BBox2_f64{p-h-gap,p+h+gap}
	clear = true
	for k in layout.nearby {
		o := &layout.obstacles[k]
		if draw_overlaps(box,o.box) || segment_intersects_rect(o.a,o.b,box) { return false,false,true }
		if segment_intersects_rect(target,end,{o.box.min-gap,o.box.max+gap}) { clear = false }
		e := o.b-o.a
		if draw_cross(d,o.a-target)*draw_cross(d,o.b-target) < 0 &&
		   draw_cross(e,target-o.a)*draw_cross(e,end-o.a) < 0 { crossed = true }
	}
	return
}

instr_callout_position :: proc(layout: ^Callout_Layout,v: Instr_View,group: []Callout_Target,page: ^Instr_Object,
                                 h: Vec2_f64) -> (pos: Vec2_f64,found: bool) {
	margin := h+{1,1.5}
	lo,hi := v.pos+margin,v.pos+2*instr_half(v)-margin
	if page != nil {
		end := page.pos+instr_paper(page.format)
		for d in 0..<2 {
			lo[d] = max(lo[d],page.pos[d]+margin[d])
			hi[d] = min(hi[d],end[d]-margin[d])
		}
	}
	target := Vec2_f64{}
	for member in group { target += member.dot }
	target /= f64(len(group))
	extent := 0.0
	for member in group { extent = max(extent,draw_len(member.dot-target)) }
	center := (target-v.pos)/CALLOUT_PITCH
	left := max(int(math.ceil((lo.x-v.pos.x)/CALLOUT_PITCH)),int(center.x)-CALLOUT_RANGE)
	right := min(int(math.floor((hi.x-v.pos.x)/CALLOUT_PITCH)),int(center.x)+CALLOUT_RANGE)
	top := max(int(math.ceil((lo.y-v.pos.y)/CALLOUT_PITCH)),int(center.y)-CALLOUT_RANGE)
	bottom := min(int(math.floor((hi.y-v.pos.y)/CALLOUT_PITCH)),int(center.y)+CALLOUT_RANGE)
	if left>right || top>bottom { return }

	// Gather neighbors once for all trials. Very long hand-placed leaders
	// may span many cells, so never probe more cells than there are labels.
	clear(&layout.nearby)
	r := layout.reach+max(extent,(CALLOUT_RANGE+1)*CALLOUT_PITCH+h.x+1)
	first,last := callout_cell(target-{r,r}),callout_cell(target+{r,r})
	if f64(last.x-first.x+1)*f64(last.y-first.y+1) > f64(len(layout.obstacles)) {
		for _,i in layout.obstacles { append(&layout.nearby,i) }
	} else {
		for x in first.x..=last.x {
			for y in first.y..=last.y {
				for k := layout.heads[{x,y}]; k!=0; k = layout.obstacles[k-1].next { append(&layout.nearby,k-1) }
			}
		}
	}
	best := max(f64)
	// Visit rows nearest the anchor first. A short clear leader wins ties.
	for row in 0..=2*CALLOUT_RANGE {
		y := int(center.y)+(row%2==0 ? -row/2 : (row+1)/2)
		if y<top || y>bottom { continue }
		py := v.pos.y+f64(y)*CALLOUT_PITCH
		if abs(py-target.y)>=best { continue }
		for word in left/64..=right/64 {
			key := [2]int{word,y}
			free := ~layout.blocked[key]
			free &= (~u64(0)<<uint(max(0,left-word*64))) & (~u64(0)>>uint(max(0,word*64+63-right)))
			for free != 0 {
				bit := intrinsics.count_trailing_zeros(free)
				free &= free-1
				p := Vec2_f64{v.pos.x+f64(word*64+int(bit))*CALLOUT_PITCH,py}
				if p.x-v.pos.x < 14+h.x && p.y-v.pos.y < 9+h.y { continue }
				dist := draw_len(p-target)
				if (len(group)==1 && dist<11) || dist>=best { continue }
				score := dist+callout_coverage(layout.mask,p,{6,3.2})*175
				// Favor some breathing room even if the glyphs just fit.
				score += 30*callout_coverage(layout.mask,p,h+{1,1})
				if score>=best { continue }
				valid := true
				for member in group {
					if draw_len(p-member.dot) < 10 { valid = false; break }
					ok,crossed,blocked := callout_clear(layout,p,member.dot,h)
					if blocked { layout.blocked[key] |= u64(1)<<bit }
					if !ok { valid = false; break }
					if crossed { score += 230 }
				}
				if !valid { continue }
				if score < best { best,pos,found = score,p,true }
			}
		}
	}
	return
}
