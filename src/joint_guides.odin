package main

import "core:math"
import "core:slice"

// Instructions need the contact on both faces, even when the inserted
// material has no recognizable end cap. Prepare conservative extents once.
Guide_Face :: struct {
	lo,hi: Vec3_f64,
	edge: Vec3_f64,
	radius: f64,
	inner: bool,
	mouth: u32,
}

guide_face :: proc(job: ^Joint_Job,id: u32) -> (g: Guide_Face) {
	m := job.model
	f := m.faces[id]
	if f.surface_type==u32(Surface_Type.Cylinder) {
		// Only a complete, unbroken ring has a constant depth at every angle.
		if f.loop_count!=2 { return }
		for lp,i in m.loops[f.loop_start:][:2] {
			if lp.coedge_count!=1 { return {} }
			eid := m.coedges[lp.coedge_start].edge_id
			e := m.edges[eid]
			if Curve_Type(e.curve_type)!=.Circle || e.radius<=JOINT_EPS { return {} }
			cap,ok := joint_other(job,eid,id)
			if !ok || abs(dot64(m.faces[cap].normal,f.normal))<JOINT_COS { return {} }
			found := false
			for rim,k in m.loops[m.faces[cap].loop_start:][:m.faces[cap].loop_count] {
				if rim.coedge_count!=1 || m.coedges[rim.coedge_start].edge_id!=eid { continue }
				if i==1 && g.inner!=(rim.is_outer==0) { return {} }
				g.mouth,g.inner,found = m.faces[cap].loop_start+u32(k),rim.is_outer==0,true
			}
			if !found { return {} }
			if i==0 { g.lo,g.radius = e.p0,e.radius }
			else {
				g.hi = e.p0
				if abs(e.radius-g.radius)>JOINT_EPS || length64(cross64(g.hi-g.lo,f.normal))>JOINT_EPS { return {} }
			}
		}
		return
	}
	if f.surface_type!=0 { return }
	b := m.bodies[f.body_id]
	g.lo,g.hi = b.bbox_max,b.bbox_min
	for lp in m.loops[f.loop_start:][:f.loop_count] {
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			e := m.edges[ce.edge_id]
			if e.curve_type!=0 {
				// Curves can reach beyond either endpoint.
				g.lo,g.hi = b.bbox_min,b.bbox_max
				continue
			}
			for k in 0..<3 {
				g.lo[k] = min(g.lo[k],e.p0[k],e.p1[k])
				g.hi[k] = max(g.hi[k],e.p0[k],e.p1[k])
			}
			if g.edge=={} { g.edge,_ = normalize64(e.p1-e.p0) }
		}
	}
	return
}

guide_bore :: proc(job: ^Joint_Job,outer,inner: u32,out: ^[dynamic]Joint) {
	m := job.model
	a,b := job.guides[outer],job.guides[inner]
	if a.inner || !b.inner || a.radius==0 || b.radius==0 { return }
	axis := m.faces[inner].normal
	gap := b.radius-a.radius
	if gap>job.result.clearance+1e-9 || gap < -JOINT_EPS { return }
	for p in ([2]Vec3_f64{a.lo,a.hi}) {
		offset := length64(cross64(p-b.lo,axis))
		if offset>JOINT_EPS || offset>gap+JOINT_EPS || gap+offset>job.result.clearance+1e-9 { return }
	}
	p,q,h := dot64(a.lo-b.lo,axis),dot64(a.hi-b.lo,axis),dot64(b.hi-b.lo,axis)
	lo,hi := max(min(p,q),min(0,h)),min(max(p,q),max(0,h))
	if hi-lo<=JOINT_EPS { return }
	j := Joint{kind=.bore,tab=m.faces[outer].body_id,slot=m.faces[inner].body_id,tip=outer,mouth=b.mouth,
	           center=b.lo+axis*((lo+hi)*0.5),axis=axis,engagement=hi-lo,count=1}
	j.contacts[0] = {tab=outer,slot=inner,gap=gap,area=2*math.PI*a.radius*(hi-lo),origin=b.lo+axis*lo,depth=hi-lo}
	append(out,j)
}

Guide_Scratch :: struct {
	levels,a,b: [dynamic]f64,
	walls: [dynamic]Joint_Contact,
}

// The scanline establishes interior membership, independently of coedge
// winding. A rectangle can only leave that interior through a trim edge.
// Test the open rectangle, allowing one analytic tangent quadrant.
guide_trim :: proc(m: ^BRP0_Model,f: BRP0_Face,o,u,v: Vec3_f64,w,h: f64,corner: ^Vec2_f64) -> bool {
	eps :: JOINT_EPS*0.1
	for lp in m.loops[f.loop_start:][:f.loop_count] {
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			e := m.edges[ce.edge_id]
			a := e.p0-o
			x,y := dot64(a,u),dot64(a,v)
			if e.curve_type==0 {
				b := e.p1-o
				q,r := dot64(b,u),dot64(b,v)
				if max(x,q)<=eps || min(x,q)>=w-eps || max(y,r)<=eps || min(y,r)>=h-eps { continue }
				// The enclosing box of an oblique edge may reach a corner
				// without the segment itself entering the contact.
				if abs(q-x)>eps && abs(r-y)>eps {
					l,t := (eps-x)/(q-x),(w-eps-x)/(q-x)
					b,d := (eps-y)/(r-y),(h-eps-y)/(r-y)
					if max(min(l,t),min(b,d))>=min(max(l,t),max(b,d)) { continue }
				}
				return false
			}
			if Curve_Type(e.curve_type)==.Nurbs {
				box: BBox2_f64
				init := false
				for c in m.nurbs_ctrls[e.nurbs_ctrl_start:][:e.nurbs_ctrl_count] {
					if c.weight<=0 { return false }
					d := c.pos-o
					bbox2_expand_point(&box,{dot64(d,u),dot64(d,v)},&init)
				}
				if init && (box.max.x<=eps || box.min.x>=w-eps || box.max.y<=eps || box.min.y>=h-eps) { continue }
				return false
			}
			r := max(e.radius,e.minor_radius)
			if x+r<=eps || x-r>=w-eps || y+r<=eps || y-r>=h-eps { continue }
			if Curve_Type(e.curve_type)!=.Arc { return false }
			p,q := brep_eval_edge(m,e,0)-o,brep_eval_edge(m,e,1)-o
			start,stop := Vec2_f64{dot64(p,u),dot64(p,v)},Vec2_f64{dot64(q,u),dot64(q,v)}
			a0,a1 := math.atan2(start.y-y,start.x-x),math.atan2(stop.y-y,stop.x-x)
			box: BBox2_f64
			init := false
			ccw := dot64(e.p1,cross64(u,v))*(e.end_angle-e.start_angle)>0
			bbox2_expand_arc(&box,{x,y},r,a0,a1,ccw,&init)
			if box.max.x<=eps || box.min.x>=w-eps || box.max.y<=eps || box.min.y>=h-eps { continue }
			if r>min(w,h)+eps || abs(abs(e.end_angle-e.start_angle)-math.PI/2)>1e-6 { return false }
			if abs(start.x-x)<eps { start,stop = stop,start }
			if abs(start.y-y)>eps || abs(stop.x-x)>eps { return false }
			side := start.x<x ? -r : r
			end := stop.y<y ? -r : r
			if abs(start.x-(side<0 ? 0 : w))>eps || abs(stop.y-(end<0 ? 0 : h))>eps { return false }
			trim := Vec2_f64{side,end}
			if corner^!={} && draw_len(corner^-trim)>eps { return false }
			corner^ = trim
		}
	}
	return true
}

guide_patch :: proc(job: ^Joint_Job,x,y: u32,o,u,v: Vec3_f64,w,h: f64,sectioned: bool,s: ^Guide_Scratch) -> (c: Joint_Contact,ok: bool) {
	m := job.model
	f,g := m.faces[x],m.faces[y]
	d := dot64(o-g.origin,g.normal)
	dx,dy := dot64(u,g.normal)*w,dot64(v,g.normal)*h
	if d+min(dx,0)+min(dy,0) < -JOINT_EPS || d+max(dx,0)+max(dy,0)>job.result.clearance+1e-9 { return }
	corner: Vec2_f64
	for face in ([2]BRP0_Face{f,g}) {
		if !guide_trim(m,face,o,u,v,w,h,&corner) { return }
		if !sectioned {
			notch_sections(m,face,o+v*(h*0.5),u,v,&s.a)
			inside := false
			for k:=0; k+1<len(s.a); k+=2 {
				if s.a[k]<w*0.5 && s.a[k+1]>w*0.5 { inside = true; break }
			}
			if !inside { return }
		}
	}
	c = {tab=x,slot=y,origin=o,across=u,along=v,width=w,depth=h,gap=d,
	     area=w*h-corner.x*corner.x*(1-math.PI/4),corner=corner.x}
	if corner.y<0 { c.origin += v*h; c.along = -v }
	return c,true
}

// Intersect the two trimmed planes in strips. Split at every trim vertex,
// including holes, and check both faces before accepting a rectangle.
// An unsupported sloping or curved boundary must never paint its bounding box.
guide_clip :: proc(job: ^Joint_Job,x,y: u32,s: ^Guide_Scratch) {
	m := job.model
	f,g := m.faces[x],m.faces[y]
	if dot64(f.normal,g.normal)>-JOINT_COS { return }
	gap := dot64(g.origin-f.origin,f.normal)
	if gap < -JOINT_EPS || gap>job.result.clearance+JOINT_EPS { return }
	u := job.guides[y].edge
	if f.area<g.area { u = job.guides[x].edge }
	v,ok := normalize64(cross64(f.normal,u))
	if !ok { return }
	u = cross64(v,f.normal)
	// Test the whole finite wall first. This retains the original trim at
	// a rounded entrance and avoids slicing a large panel for a small hole.
	for face in ([2]BRP0_Face{f,g}) {
		if face.loop_count!=1 { continue }
		lp := m.loops[face.loop_start]
		if lp.coedge_count!=4 { continue }
		lo,hi := Vec2_f64{max(f64),max(f64)},Vec2_f64{-max(f64),-max(f64)}
		straight := true
		for ce in m.coedges[lp.coedge_start:][:4] {
			e := m.edges[ce.edge_id]
			if e.curve_type!=0 { straight = false; break }
			for point in ([2]Vec3_f64{e.p0,e.p1}) {
				a,b := dot64(point-f.origin,u),dot64(point-f.origin,v)
				lo,hi = {min(lo.x,a),min(lo.y,b)},{max(hi.x,a),max(hi.y,b)}
			}
		}
		if !straight || min(hi.x-lo.x,hi.y-lo.y)<=JOINT_EPS { continue }
		o := f.origin+lo.x*u+lo.y*v
		w,h := hi.x-lo.x,hi.y-lo.y
		// A smaller wall may end inside the other one's clearance.
		if face.area>min(f.area,g.area)+JOINT_EPS { continue }
		if ct,valid := guide_patch(job,x,y,o,u,v,w,h,false,s); valid {
			append(&s.walls,ct)
			return
		}
	}
	clear(&s.levels)
	a,b := -max(f64),max(f64)
	for face in ([2]BRP0_Face{f,g}) {
		lo,hi := max(f64),-max(f64)
		for lp in m.loops[face.loop_start:][:face.loop_count] {
			for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
				e := m.edges[ce.edge_id]
				for t in ([2]f64{0,1}) {
					d := dot64(brep_eval_edge(m,e,t)-f.origin,v)
					lo,hi = min(lo,d),max(hi,d)
					append(&s.levels,d)
				}
			}
		}
		a,b = max(a,lo),min(b,hi)
	}
	if b-a<=JOINT_EPS { return }
	slice.sort(s.levels[:])
	first := len(s.walls)
	for hi,i in s.levels[1:] {
		lo := s.levels[i]
		if lo<a || hi>b || hi-lo<=JOINT_EPS { continue }
		p := f.origin+v*((lo+hi)*0.5)
		notch_sections(m,f,p,u,v,&s.a)
		notch_sections(m,g,p,u,v,&s.b)
		l,r := 0,0
		for l+1<len(s.a) && r+1<len(s.b) {
			left,right := max(s.a[l],s.b[r]),min(s.a[l+1],s.b[r+1])
			if s.a[l+1]<s.b[r+1] { l+=2 } else { r+=2 }
			w,h := right-left,hi-lo
			if w<=JOINT_EPS { continue }
			o := f.origin+u*left+v*lo
			ct,valid := guide_patch(job,x,y,o,u,v,w,h,true,s)
			if !valid { continue }
			merged := false
			for &old in s.walls[first:] {
				if old.corner==0 && ct.corner==0 && old.along==v && old.across==u && abs(old.width-w)<1e-7 && length64(o-old.origin-v*old.depth)<1e-7 {
					old.depth += h
					old.area += w*h
					merged = true
					break
				}
			}
			if !merged { append(&s.walls,ct) }
		}
	}
}

// A pair of walls must border the same opening. Sharing a body, orientation
// or nominal width is insufficient, especially on repeated rows of slots.
guide_borders :: proc(job: ^Joint_Job,lid,wall: u32) -> bool {
	m := job.model
	lp := m.loops[lid]
	for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
		s,ok := joint_other(job,ce.edge_id,lp.face_id)
		if ok && s==wall { return true }
	}
	return false
}

guide_mouth :: proc(job: ^Joint_Job,x,y: u32,inside: Vec3_f64) -> (lid: u32,ok: bool) {
	m := job.model
	f := m.faces[x]
	for lp in m.loops[f.loop_start:][:f.loop_count] {
		for ce in m.coedges[lp.coedge_start:][:lp.coedge_count] {
			cap,valid := joint_other(job,ce.edge_id,x)
			if !valid || abs(dot64(m.faces[cap].normal,f.normal))>JOINT_EPS { continue }
			if dot64(inside-m.faces[cap].origin,m.faces[cap].normal)>JOINT_EPS { continue }
			for i in m.faces[cap].loop_start..<m.faces[cap].loop_start+m.faces[cap].loop_count {
				if guide_borders(job,i,x) && guide_borders(job,i,y) { return i,true }
			}
		}
	}
	return
}

guide_range :: proc(c: Joint_Contact,p,n: Vec3_f64) -> (lo,hi: f64) {
	d := dot64(c.origin-p,n)
	x,y := c.width*dot64(c.across,n),c.depth*dot64(c.along,n)
	return d+min(x,0)+min(y,0),d+max(x,0)+max(y,0)
}

// A cutout may separate two contacts even when both face IDs match.
guide_connected :: proc(a,b: Joint_Contact) -> bool {
	if a.tab!=b.tab || a.slot!=b.slot { return false }
	x0,x1 := guide_range(b,a.origin,a.across)
	y0,y1 := guide_range(b,a.origin,a.along)
	w,h := min(a.width,x1)-max(0,x0),min(a.depth,y1)-max(0,y0)
	return min(w,h)>= -JOINT_EPS && max(w,h)>JOINT_EPS
}

guide_capture :: proc(job: ^Joint_Job,walls: []Joint_Contact,begin: int,out: ^[dynamic]Joint) {
	m := job.model
	for a,i in walls {
		n := m.faces[a.slot].normal
		for b in walls[i+1:] {
			if dot64(m.faces[b.slot].normal,n)>-JOINT_COS { continue }
			width := dot64(b.origin-a.origin,n)
			if width<=JOINT_EPS { continue }
			lid,ok := guide_mouth(job,a.slot,b.slot,a.origin+(a.across*a.width+a.along*a.depth)*0.5)
			if !ok { continue }
			lp := m.loops[lid]
			axis := -m.faces[lp.face_id].normal
			u := cross64(axis,n)
			// Require actual shared depth and width in the opening.
			l1,h1 := guide_range(a,a.origin,u)
			l2,h2 := guide_range(b,a.origin,u)
			left,right := max(l1,l2),min(h1,h2)
			l1,h1 = guide_range(a,a.origin,axis)
			l2,h2 = guide_range(b,a.origin,axis)
			start,end := max(l1,l2),min(h1,h2)
			if right-left<=JOINT_EPS || end-start<=JOINT_EPS { continue }
			// Closing faces must lie *between* the guides. This excludes
			// the shoulders above the mouth and long supports outside it.
			j := Joint{kind=.guide,tab=m.faces[a.tab].body_id,slot=m.faces[a.slot].body_id,tip=a.tab,
			           mouth=lid,axis=axis,engagement=end-start,count=2,
			           center=a.origin+(n*width+u*(left+right)+axis*(start+end))*0.5}
			j.contacts[0],j.contacts[1] = a,b
			for c in walls {
				if abs(dot64(m.faces[c.slot].normal,u))<JOINT_COS { continue }
				lo,hi := guide_range(c,a.origin,n)
				if lo < -job.result.clearance-JOINT_EPS || hi>width+job.result.clearance+JOINT_EPS ||
				   hi-lo<width-JOINT_EPS { continue }
				z0,z1 := guide_range(c,a.origin,axis)
				if min(z1,end)-max(z0,start)<=JOINT_EPS { continue }
				d := dot64(c.origin-a.origin,u)
				stop := dot64(m.faces[c.slot].normal,u)>0 ? left : right
				if abs(d-stop)>job.result.clearance+JOINT_EPS { continue }
				if !guide_borders(job,lid,c.slot) { continue }
				j.contacts[j.count] = c
				j.count += 1
				if j.count==4 { break }
			}
			if j.count<3 || lp.is_outer==0 && j.count<4 { continue }
			duplicate := false
			for &prev in out^[begin:] {
				if prev.kind!=.guide || prev.tab!=j.tab || prev.slot!=j.slot { continue }
				for c in prev.contacts[:prev.count] {
					if c.tab==a.tab && c.slot==a.slot && c.origin==a.origin { duplicate = true }
				}
			}
			if duplicate { continue }
			// A notch can straddle multiple laminated sheets. Retain all
			// connected wall strips and the transverse cheek at the seat.
			if j.count==3 && j.contacts[2].area >= width*(end-start)-JOINT_EPS {
				seat := j.contacts[2]
				for c in walls {
					if abs(dot64(m.faces[c.slot].normal,axis))<JOINT_COS { continue }
					lo,hi := guide_range(c,a.origin,n)
					if abs(lo)>JOINT_EPS || abs(hi-width)>JOINT_EPS { continue }
					z := dot64(c.origin-a.origin,axis)
					if min(abs(z-start),abs(z-end))>job.result.clearance+JOINT_EPS { continue }
					p,q := guide_range(c,seat.origin,m.faces[seat.slot].normal)
					if abs(q)>JOINT_EPS || p>= -JOINT_EPS { continue }
					j.contacts[j.count] = c
					j.count += 1
					j.axis = m.faces[seat.slot].normal
					break
				}
			}
			spans: [dynamic]Joint_Contact
			for k:=0; k<2 || k<len(spans); k+=1 {
				strip := a
				if k==1 { strip = b }
				else if k>=2 {
					if k<j.count { continue }
					strip = spans[k]
				}
				for c in walls {
					if c==a || c==b || !guide_connected(strip,c) { continue }
					if len(spans)==0 {
						spans = make([dynamic]Joint_Contact,context.temp_allocator)
						append(&spans,..j.contacts[:j.count])
					}
					if !slice.contains(spans[:],c) { append(&spans,c) }
				}
			}
			j.spans = spans[:]
			append(out,j)
		}
	}
}

guide_match :: proc(job: ^Joint_Job,pair: Joint_Pair,begin: int,out: ^[dynamic]Joint) {
	m := job.model
	a,b := m.bodies[pair.tab],m.bodies[pair.slot]
	// Captured material must enter the other body's bounds. Eliminate
	// sheets that only rest against each other before touching any trims.
	for k in 0..<3 {
		if min(a.bbox_max[k],b.bbox_max[k])-max(a.bbox_min[k],b.bbox_min[k])<=JOINT_EPS { return }
	}
	s := &job.scratch[lane_idx()]
	clear(&s.walls)
	for x in a.face_start..<a.face_start+a.face_count {
		f := &job.guides[x]
		if f.radius>0 {
			for y in b.face_start..<b.face_start+b.face_count {
				if job.guides[y].radius==0 { continue }
				if f.inner { guide_bore(job,y,x,out) } else { guide_bore(job,x,y,out) }
			}
			continue
		}
		if f.edge=={} { continue }
		near :: proc(f: ^Guide_Face,lo,hi: Vec3_f64,gap: f64) -> bool {
			for k in 0..<3 { if f.hi[k]+gap<lo[k] || f.lo[k]-gap>hi[k] { return false } }
			return true
		}
		gap := job.result.clearance+JOINT_EPS
		if !near(f,b.bbox_min,b.bbox_max,gap) { continue }
		for y in b.face_start..<b.face_start+b.face_count {
			g := &job.guides[y]
			if g.edge=={} || !near(f,g.lo,g.hi,gap) { continue }
			known := false
			for &j in out^[begin:] {
				for c in mating_spans(&j) {
					if c.tab==x && c.slot==y || c.tab==y && c.slot==x { known = true; break }
				}
			}
			if known { continue }
			guide_clip(job,x,y,s)
		}
	}
	if len(s.walls)<3 { return }
	guide_capture(job,s.walls[:],begin,out)
	for &c in s.walls { c.tab,c.slot = c.slot,c.tab }
	guide_capture(job,s.walls[:],begin,out)
}
